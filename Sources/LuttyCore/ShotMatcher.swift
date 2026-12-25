import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CryptoKit
import Foundation
import simd

/// Role of a sampled media asset for `ShotMatcher` caching and rendering.
public enum ShotMatchSampleRole: String, Codable, Equatable, Hashable, Sendable {
    case target
    case reference
}

/// One sampled linear Rec.709 pixel paired with its soft skin mask weight (`0...1`).
struct ShotMatchSample: Equatable, Sendable {
    let rgb: SIMD3<Float>
    let skinWeight: Float
}

/// Compact, persistent per-asset stats payload stored in `AnalysisCache` under `shots.match-stats`.
struct ShotMatchFrameStats: Codable, Equatable, Sendable {
    let statsRevision: Int
    let frameCount: Int
    let facesDetected: Int
    let usedVisionFaces: Bool
    /// Little-endian packed Float32 quads `(r, g, b, skinWeight)` capped to `ShotMatcher.maxStoredSamples`.
    let samplesBase64: String

    init(
        statsRevision: Int = ShotMatcher.statsRevision,
        frameCount: Int,
        facesDetected: Int,
        usedVisionFaces: Bool,
        samples: [ShotMatchSample]
    ) {
        self.statsRevision = statsRevision
        self.frameCount = frameCount
        self.facesDetected = max(0, facesDetected)
        self.usedVisionFaces = usedVisionFaces
        self.samplesBase64 = Self.encodeSamples(samples)
    }

    var samples: [ShotMatchSample] {
        Self.decodeSamples(samplesBase64)
    }

    private static func encodeSamples(_ samples: [ShotMatchSample]) -> String {
        var data = Data(capacity: samples.count * 16)
        for sample in samples {
            var r = sample.rgb.x.bitPattern.littleEndian
            var g = sample.rgb.y.bitPattern.littleEndian
            var b = sample.rgb.z.bitPattern.littleEndian
            var w = sample.skinWeight.bitPattern.littleEndian
            withUnsafeBytes(of: &r) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &g) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &b) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &w) { data.append(contentsOf: $0) }
        }
        return data.base64EncodedString()
    }

    private static func decodeSamples(_ base64: String) -> [ShotMatchSample] {
        guard let data = Data(base64Encoded: base64), data.count >= 16, data.count % 16 == 0 else {
            return []
        }
        let count = data.count / 16
        var result: [ShotMatchSample] = []
        result.reserveCapacity(count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let offset = i * 16
                let rBits = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
                let gBits = raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).littleEndian
                let bBits = raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self).littleEndian
                let wBits = raw.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self).littleEndian
                let rgb = SIMD3<Float>(
                    Float(bitPattern: rBits),
                    Float(bitPattern: gBits),
                    Float(bitPattern: bBits)
                )
                let w = Float(bitPattern: wBits)
                if rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite, w.isFinite {
                    result.append(ShotMatchSample(rgb: rgb, skinWeight: min(1, max(0, w))))
                }
            }
        }
        return result
    }
}

/// Pre-extracted reference statistics and metadata reusable across a batch of `ShotMatcher` targets.
public struct PreparedShotMatchReference: Sendable {
    public let input: ShotMatchInput
    public let referenceMode: ShotMatchReference.Mode
    public let facesDetected: Int
    public let cacheHit: Bool
    let stats: ShotMatchFrameStats
    let gradeHash: String
}

/// Off-main solver computing an editable `ShotMatchLayer` from proxy frames in linear Rec.709 and Oklab.
public struct ShotMatcher: Sendable {
    public static let cacheFeatureID = "shots.match-stats"
    public static let cacheModelID = "oklab-mkl-vision"
    public static let cacheModelVersion = "1"
    public static let cacheSchemaVersion = 2
    public static let statsRevision = 6
    public static let maxProxyLongEdge: CGFloat = 384
    static let maxStoredSamples = 4_096
    static let minVideoPerFrameSamples = 2_048

    private let engine: GradeEngine
    private let cache: AnalysisCache?

    public init(engine: GradeEngine = GradeEngine(), useCache: Bool = true) {
        self.engine = engine
        self.cache = useCache ? AnalysisCache.shared : nil
    }

    package init(engine: GradeEngine = GradeEngine(), cache: AnalysisCache?) {
        self.engine = engine
        self.cache = cache
    }

    // MARK: - Public API (URL-based)

    /// Extracts and caches reference statistics once so batch matches across many targets avoid redundant
    /// reference decoding, Vision face detection, and `AnalysisCache` lookups.
    public func prepareReference(
        _ reference: ShotMatchInput,
        referenceMode: ShotMatchReference.Mode = .graded,
        useCache: Bool = true
    ) async throws -> PreparedShotMatchReference {
        let extracted = try await extractStats(
            for: reference,
            role: .reference,
            referenceMode: referenceMode,
            useCache: useCache
        )
        return PreparedShotMatchReference(
            input: reference,
            referenceMode: referenceMode,
            facesDetected: extracted.stats.facesDetected,
            cacheHit: extracted.cacheHit,
            stats: extracted.stats,
            gradeHash: extracted.gradeHash
        )
    }

    /// Pre-warms `AnalysisCache` for a target input without mutating workspace state.
    /// Returns `true` if the target stats were already present in cache.
    public func warmTargetCache(
        for target: ShotMatchInput,
        useCache: Bool = true
    ) async throws -> Bool {
        try await extractStats(
            for: target,
            role: .target,
            referenceMode: nil,
            useCache: useCache
        ).cacheHit
    }

    /// Matches a target photo/video/shot to a pre-extracted `PreparedShotMatchReference` and returns diagnostics.
    public func match(
        target: ShotMatchInput,
        preparedReference: PreparedShotMatchReference,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto,
        useCache: Bool = true
    ) async throws -> ShotMatchResult {
        let started = ContinuousClock.now
        try Task.checkCancellation()

        let reference = preparedReference.input
        let referenceMode = preparedReference.referenceMode
        // A look can also change the exposure before it is measured, so it is left out on both sides.
        let target = referenceMode == .light ? ShotMatchInput(url: target.url, grade: target.grade.withoutLook,
                                                              frameTime: target.frameTime, shotSectionID: target.shotSectionID) : target

        // When matching a clip (or shot) to a frame of the same file in `.graded` mode, strip the target's own
        // Shot Match layer so self-matching neither compounds on recompute nor marks itself stale immediately.
        let needsSameClipStrip: Bool = {
            guard reference.url.standardizedFileURL == target.url.standardizedFileURL,
                  referenceMode != .source else {
                return false
            }
            if let targetShotID = target.shotSectionID {
                return reference.grade.shotGrades.shotMatch(for: targetShotID) != nil
            }
            return reference.grade.shotMatch != nil
        }()

        let refStats: ShotMatchFrameStats
        let refCacheHit: Bool
        let refGradeHash: String
        if needsSameClipStrip {
            var strippedGrade = reference.grade
            if let targetShotID = target.shotSectionID {
                strippedGrade.shotGrades.setShotMatch(nil, for: targetShotID)
            } else {
                strippedGrade.shotMatch = nil
            }
            let strippedReference = ShotMatchInput(
                url: reference.url,
                grade: strippedGrade,
                frameTime: reference.frameTime,
                shotSectionID: reference.shotSectionID
            )
            let refExtracted = try await extractStats(
                for: strippedReference,
                role: .reference,
                referenceMode: referenceMode,
                useCache: useCache
            )
            refStats = refExtracted.stats
            refCacheHit = refExtracted.cacheHit
            refGradeHash = refExtracted.gradeHash
        } else {
            refStats = preparedReference.stats
            refCacheHit = preparedReference.cacheHit
            refGradeHash = preparedReference.gradeHash
        }
        try Task.checkCancellation()

        let tgtExtracted = try await extractStats(
            for: target,
            role: .target,
            referenceMode: nil,
            useCache: useCache,
            skipPostScene: referenceMode == .light
        )
        try Task.checkCancellation()

        let tgtStats = tgtExtracted.stats
        var resolvedOptions = options
        resolvedOptions.skinAware = Self.resolveSkinAware(
            requested: options,
            mode: skinAwareMode,
            targetFacesDetected: tgtStats.facesDetected,
            referenceFacesDetected: refStats.facesDetected
        )

        let solution: LightMatchSolution
        if tgtExtracted.prepared.rendersScene {
            solution = try await solveSceneReferredURL(
                targetExtracted: tgtExtracted,
                referenceSamples: refStats.samples,
                targetFacesDetected: tgtStats.facesDetected,
                referenceFacesDetected: refStats.facesDetected,
                options: resolvedOptions,
                referenceMode: referenceMode
            )
        } else {
            solution = Self.solveWithOutcome(
                targetSamples: tgtStats.samples,
                referenceSamples: refStats.samples,
                targetFacesDetected: tgtStats.facesDetected,
                referenceFacesDetected: refStats.facesDetected,
                options: resolvedOptions,
                referenceMode: referenceMode
            )
        }
        let refMetadata = ShotMatchReference(
            path: reference.url.standardizedFileURL.path,
            frameTime: reference.frameTime,
            referenceMode: referenceMode,
            sourceSummary: reference.url.lastPathComponent,
            facesDetected: refStats.facesDetected,
            targetFacesDetected: tgtStats.facesDetected,
            referenceGradeHash: referenceMode == .source ? nil : refGradeHash,
            shotSectionID: reference.shotSectionID
        )
        let layer = ShotMatchLayer(reference: refMetadata, parameters: solution.parameters, options: resolvedOptions)
        let elapsed = started.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        return ShotMatchResult(
            layer: layer,
            targetFacesDetected: tgtStats.facesDetected,
            referenceFacesDetected: refStats.facesDetected,
            targetCacheHit: tgtExtracted.cacheHit,
            referenceCacheHit: refCacheHit,
            elapsedMilliseconds: elapsedMs,
            skippedReason: solution.skippedReason
        )
    }

    /// Matches a target photo/video/shot to a reference photo/video frame, using `AnalysisCache` when configured.
    public func match(
        target: ShotMatchInput,
        reference: ShotMatchInput,
        referenceMode: ShotMatchReference.Mode = .graded,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto
    ) async throws -> ShotMatchLayer {
        try await matchWithResult(
            target: target,
            reference: reference,
            referenceMode: referenceMode,
            options: options,
            skinAwareMode: skinAwareMode
        ).layer
    }

    /// Matches a target photo/video/shot to a reference photo/video frame and returns diagnostics alongside the layer.
    public func matchWithResult(
        target: ShotMatchInput,
        reference: ShotMatchInput,
        referenceMode: ShotMatchReference.Mode = .graded,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto
    ) async throws -> ShotMatchResult {
        try Task.checkCancellation()

        // Strip the target's own Shot Match layer ahead of `prepareReference` on same-clip `.graded` matches
        // so we never extract the unstripped reference before discarding it.
        let effectiveReference: ShotMatchInput
        if reference.url.standardizedFileURL == target.url.standardizedFileURL && referenceMode != .source {
            var strippedGrade = reference.grade
            if let targetShotID = target.shotSectionID {
                strippedGrade.shotGrades.setShotMatch(nil, for: targetShotID)
            } else {
                strippedGrade.shotMatch = nil
            }
            effectiveReference = ShotMatchInput(
                url: reference.url,
                grade: strippedGrade,
                frameTime: reference.frameTime,
                shotSectionID: reference.shotSectionID
            )
        } else {
            effectiveReference = reference
        }

        let preparedReference = try await prepareReference(
            effectiveReference,
            referenceMode: referenceMode,
            useCache: true
        )
        return try await match(
            target: target,
            preparedReference: preparedReference,
            options: options,
            skinAwareMode: skinAwareMode,
            useCache: true
        )
    }

    // MARK: - Public API (In-Memory CIImage)

    /// Matches two in-memory `CIImage` frames directly (useful for live viewer frames and unit tests).
    public func match(
        targetImage: CIImage,
        targetGrade: Grade = Grade(),
        targetPictureOwner: UUID? = nil,
        targetIsHDR: Bool = false,
        referenceImage: CIImage,
        referenceGrade: Grade = Grade(),
        referencePictureOwner: UUID? = nil,
        referenceIsHDR: Bool = false,
        reference: ShotMatchReference = ShotMatchReference(),
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto,
        allowVision: Bool = true
    ) async throws -> ShotMatchLayer {
        try await matchWithOutcome(
            targetImage: targetImage,
            targetGrade: targetGrade,
            targetPictureOwner: targetPictureOwner,
            targetIsHDR: targetIsHDR,
            referenceImage: referenceImage,
            referenceGrade: referenceGrade,
            referencePictureOwner: referencePictureOwner,
            referenceIsHDR: referenceIsHDR,
            reference: reference,
            options: options,
            skinAwareMode: skinAwareMode,
            allowVision: allowVision,
            checkSceneMismatch: true
        ).layer
    }

    func matchWithOutcome(
        targetImage: CIImage,
        targetGrade: Grade = Grade(),
        targetPictureOwner: UUID? = nil,
        targetIsHDR: Bool = false,
        referenceImage: CIImage,
        referenceGrade: Grade = Grade(),
        referencePictureOwner: UUID? = nil,
        referenceIsHDR: Bool = false,
        reference: ShotMatchReference = ShotMatchReference(),
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto,
        allowVision: Bool = true,
        checkSceneMismatch: Bool = true
    ) async throws -> (layer: ShotMatchLayer, skippedReason: String?) {
        try Task.checkCancellation()
        let referenceMode = reference.referenceMode
        let targetGrade = referenceMode == .light ? targetGrade.withoutLook : targetGrade
        let renderedReference = engine.renderForShotMatchReference(
            referenceImage,
            with: referenceGrade,
            mode: referenceMode,
            pictureOwner: referencePictureOwner,
            sourceIsHDR: referenceIsHDR
        )
        let refStats = try extractProxyStats(
            from: [renderedReference],
            sourceIsHDR: referenceIsHDR,
            allowVision: allowVision
        )
        try Task.checkCancellation()

        let solution: LightMatchSolution
        let resolvedOptions: ShotMatchOptions
        let targetFacesDetected: Int
        if targetGrade.rendersScene {
            let scenePair = engine.renderForShotMatchTargetSceneLight(
                targetImage,
                with: targetGrade,
                pictureOwner: targetPictureOwner
            )
            let sceneStats = try extractProxyStats(
                from: [scenePair.sceneLight],
                visionGuides: [scenePair.visionGuide],
                sourceIsHDR: false,
                allowVision: allowVision
            )
            var opts = options
            opts.skinAware = Self.resolveSkinAware(
                requested: options,
                mode: skinAwareMode,
                targetFacesDetected: sceneStats.facesDetected,
                referenceFacesDetected: refStats.facesDetected
            )
            resolvedOptions = opts

            let stage1 = Self.solveSceneStage1EVAndWB(
                targetSceneSamples: sceneStats.samples,
                referenceSamples: refStats.samples,
                targetGrade: targetGrade,
                targetPictureOwner: targetPictureOwner,
                targetFacesDetected: sceneStats.facesDetected,
                referenceFacesDetected: refStats.facesDetected,
                options: resolvedOptions,
                referenceMode: referenceMode
            )
            try Task.checkCancellation()
            if referenceMode == .light {
                targetFacesDetected = sceneStats.facesDetected
                solution = Self.finalizeLightMatch(
                    rawExposureEV: stage1.rawExposureEV,
                    rawWarmth: stage1.rawWarmth,
                    rawTint: stage1.rawTint,
                    targetPostEVSamples: stage1.postEVDisplaySamples,
                    referenceSamples: refStats.samples,
                    checkSceneMismatch: checkSceneMismatch
                )
            } else {
                let stage1Layer = ShotMatchLayer(
                    parameters: ShotMatchParameters(
                        exposureEV: stage1.exposureEV,
                        warmth: stage1.rawWarmth,
                        tint: stage1.rawTint
                    ),
                    options: ShotMatchOptions(strength: 1, toneStrength: 1, colorStrength: 1, skinAware: false)
                )
                let renderedPostScene = engine.renderForShotMatchTargetPostScene(
                    targetImage,
                    with: targetGrade,
                    sceneMatch: stage1Layer,
                    pictureOwner: targetPictureOwner,
                    sourceIsHDR: targetIsHDR
                )
                let postSceneStats = try extractProxyStats(
                    from: [renderedPostScene],
                    sourceIsHDR: targetIsHDR,
                    allowVision: allowVision && sceneStats.facesDetected > 0
                )
                targetFacesDetected = max(sceneStats.facesDetected, postSceneStats.facesDetected)
                let parameters = Self.solveStage2CurveAndMKL(
                    exposureEV: stage1.exposureEV,
                    warmth: stage1.rawWarmth,
                    tint: stage1.rawTint,
                    targetPostSamples: postSceneStats.samples,
                    referenceSamples: refStats.samples,
                    targetFacesDetected: targetFacesDetected,
                    referenceFacesDetected: refStats.facesDetected,
                    options: resolvedOptions
                )
                solution = LightMatchSolution(parameters: parameters, skippedReason: nil)
            }
        } else {
            let renderedTarget = engine.renderForShotMatchTarget(
                targetImage,
                with: targetGrade,
                pictureOwner: targetPictureOwner,
                sourceIsHDR: targetIsHDR
            )
            try Task.checkCancellation()
            let tgtStats = try extractProxyStats(
                from: [renderedTarget],
                sourceIsHDR: targetIsHDR,
                allowVision: allowVision
            )
            targetFacesDetected = tgtStats.facesDetected
            var opts = options
            opts.skinAware = Self.resolveSkinAware(
                requested: options,
                mode: skinAwareMode,
                targetFacesDetected: tgtStats.facesDetected,
                referenceFacesDetected: refStats.facesDetected
            )
            resolvedOptions = opts
            solution = Self.solveWithOutcome(
                targetSamples: tgtStats.samples,
                referenceSamples: refStats.samples,
                targetFacesDetected: tgtStats.facesDetected,
                referenceFacesDetected: refStats.facesDetected,
                options: resolvedOptions,
                referenceMode: referenceMode,
                checkSceneMismatch: checkSceneMismatch
            )
        }

        var resolvedReference = reference
        resolvedReference.facesDetected = refStats.facesDetected
        resolvedReference.targetFacesDetected = targetFacesDetected
        if resolvedReference.shotSectionID == nil {
            resolvedReference.shotSectionID = referencePictureOwner
        }
        if resolvedReference.referenceMode != .source && resolvedReference.referenceGradeHash == nil {
            resolvedReference.referenceGradeHash = GradeEngine.shotMatchGradeHash(
                for: referenceGrade,
                sourceURL: nil,
                role: .reference,
                referenceMode: resolvedReference.referenceMode,
                pictureOwner: resolvedReference.shotSectionID
            )
        }
        let layer = ShotMatchLayer(reference: resolvedReference, parameters: solution.parameters, options: resolvedOptions)
        return (layer, solution.skippedReason)
    }

    static func resolveSkinAware(
        requested: ShotMatchOptions,
        mode: ShotMatchSkinAwareMode,
        targetFacesDetected: Int,
        referenceFacesDetected: Int
    ) -> Bool {
        switch mode {
        case .on:
            true
        case .off:
            false
        case .auto:
            requested.skinAware || targetFacesDetected > 0 || referenceFacesDetected > 0
        }
    }

    // MARK: - URL Extraction & AnalysisCache Wiring

    private struct CacheKeyParameters: Encodable {
        let sampleRole: String
        let referenceMode: String?
        let shotSectionID: UUID?
        let frameTimeMs: Int64?
        let spanStartMs: Int64?
        let spanEndMs: Int64?
        let maxFrames: Int
        let gradeHash: String
        let sourceIsHDR: Bool
        let statsRevision: Int
    }

    private struct SourceFrameSample {
        let image: CIImage
        let time: Double?
        let owner: UUID?
    }

    private struct ExtractedStats {
        let stats: ShotMatchFrameStats
        let cacheHit: Bool
        let gradeHash: String
        let prepared: Grade
        let sourceIsHDR: Bool
        let shotSectionID: UUID?
        let sourceFramesForPostScene: [SourceFrameSample]
    }

    private func extractStats(
        for input: ShotMatchInput,
        role: ShotMatchSampleRole,
        referenceMode: ShotMatchReference.Mode?,
        useCache: Bool = true,
        skipPostScene: Bool = false
    ) async throws -> ExtractedStats {
        if role == .reference, referenceMode == .light {
            return try await extractStats(for: ShotMatchInput(url: input.url, grade: input.grade.withoutLook, frameTime: input.frameTime,
                                                              shotSectionID: input.shotSectionID),
                                          role: .reference, referenceMode: .graded, useCache: useCache)
        }
        let activeCache = useCache ? cache : nil
        guard input.url.isFileURL else {
            throw LuttyError.message("Shot Match source URL must be a local file URL.")
        }
        try Task.checkCancellation()
        let standardized = input.url.standardizedFileURL
        let isVideo = GradeEngine.isVideo(standardized)

        // Prepare grade once (resolves input profile and Auto when needed for target or graded reference).
        let prepared: Grade
        if role == .reference && referenceMode == .source {
            var sourceOnly = input.grade
            sourceOnly.input = input.grade.input.supported(for: standardized)
            if !isVideo { sourceOnly.technicalLook = nil }
            prepared = sourceOnly
        } else {
            prepared = try await engine.preparedGrade(for: standardized, with: input.grade)
        }
        try Task.checkCancellation()

        // Resolve HDR transfer state for videos so solver and kernel decode/encode with the exact same transfer.
        let sourceIsHDR: Bool
        if !isVideo || prepared.input.isLog {
            sourceIsHDR = false
        } else if prepared.input.hdrTransferOverride != nil {
            sourceIsHDR = true
        } else {
            let asset = try? await MediaFormats.prepareVideoAsset(standardized)
            let track = try? await asset?.loadTracks(withMediaType: .video).first
            let descriptions = (try? await track?.load(.formatDescriptions)) ?? []
            sourceIsHDR = ViewerSurface.isHighDynamicRange(
                sourceIsTaggedHDR: VideoTransfer.of(descriptions).isHDR,
                input: prepared.input
            )
        }

        // Resolve span (for multi-frame video sampling) before building cache key so key captures PTS / span.
        var spanStart: Double?
        var spanEnd: Double?
        var sampleTimes: [Double] = []
        let maxFrames: Int
        let hasExplicitFrameTime: Bool
        if isVideo {
            if let explicitTime = input.frameTime, explicitTime.isFinite {
                let clamped = max(0, explicitTime)
                sampleTimes = [clamped]
                maxFrames = 1
                hasExplicitFrameTime = true
            } else {
                let resolved = try await resolveVideoSamplePlan(
                    url: standardized,
                    grade: prepared,
                    shotSectionID: input.shotSectionID
                )
                spanStart = resolved.spanStart
                spanEnd = resolved.spanEnd
                sampleTimes = resolved.times
                maxFrames = resolved.times.count
                hasExplicitFrameTime = false
            }
        } else {
            maxFrames = 1
            hasExplicitFrameTime = false
        }

        let effectiveOwner: UUID? = input.shotSectionID
        // Use the single canonical grade hash function (shared with Workspace stale detection).
        let gradeHash = GradeEngine.shotMatchGradeHash(
            for: input.grade,
            sourceURL: standardized,
            role: role,
            referenceMode: referenceMode,
            pictureOwner: effectiveOwner
        )

        let needsGPUPostScene = !skipPostScene && role == .target && prepared.rendersScene && (
            prepared.hasActiveSceneBloom ||
            prepared.geometry.removeVignetting ||
            prepared.geometry.removeFringing ||
            (effectiveOwner == nil && prepared.shotGrades.hasAnyPictureDelta)
        )

        let sourceFingerprint = SourceFingerprint(standardized)
        let cacheKey: AnalysisCacheKey?
        if let sourceFingerprint {
            let params = CacheKeyParameters(
                sampleRole: role.rawValue,
                referenceMode: referenceMode?.rawValue,
                shotSectionID: effectiveOwner,
                frameTimeMs: input.frameTime.map { Int64((max(0, $0) * 1000.0).rounded()) },
                spanStartMs: spanStart.map { Int64(($0 * 1000.0).rounded()) },
                spanEndMs: spanEnd.map { Int64(($0 * 1000.0).rounded()) },
                maxFrames: maxFrames,
                gradeHash: gradeHash,
                sourceIsHDR: sourceIsHDR,
                statsRevision: Self.statsRevision
            )
            cacheKey = try? AnalysisCacheKey(
                source: sourceFingerprint,
                featureID: Self.cacheFeatureID,
                modelID: Self.cacheModelID,
                modelVersion: Self.cacheModelVersion,
                parameters: params,
                schemaVersion: Self.cacheSchemaVersion
            )
        } else {
            cacheKey = nil
        }

        var snapshot: AnalysisCache.Snapshot?
        if let activeCache, let key = cacheKey, !needsGPUPostScene {
            try Task.checkCancellation()
            snapshot = try? activeCache.get([key])
            if let data = snapshot?.hits[key],
               SourceFingerprint(standardized) == sourceFingerprint,
               let cached = try? JSONDecoder().decode(ShotMatchFrameStats.self, from: data),
               cached.statsRevision == Self.statsRevision,
               !cached.samples.isEmpty {
                return ExtractedStats(
                    stats: cached,
                    cacheHit: true,
                    gradeHash: gradeHash,
                    prepared: prepared,
                    sourceIsHDR: sourceIsHDR,
                    shotSectionID: effectiveOwner,
                    sourceFramesForPostScene: []
                )
            }
        }

        try Task.checkCancellation()
        var renderedFrames: [CIImage] = []
        var visionGuides: [CIImage] = []
        var sourceFramesForPostScene: [SourceFrameSample] = []
        let useSceneLightSampling = role == .target && prepared.rendersScene

        if !isVideo {
            let still = try engine.openStill(
                standardized,
                preview: true,
                lensCorrection: prepared.geometry.rawLensCorrection,
                input: prepared.input
            )
            if useSceneLightSampling {
                let pair = engine.renderForShotMatchTargetSceneLight(still, with: prepared, pictureOwner: effectiveOwner)
                renderedFrames.append(pair.sceneLight)
                visionGuides.append(pair.visionGuide)
                if needsGPUPostScene {
                    sourceFramesForPostScene.append(SourceFrameSample(image: still, time: nil, owner: effectiveOwner))
                }
            } else {
                let rendered = renderSampleImage(
                    still,
                    with: prepared,
                    role: role,
                    referenceMode: referenceMode,
                    time: nil,
                    pictureOwner: effectiveOwner,
                    sourceIsHDR: sourceIsHDR
                )
                renderedFrames.append(rendered)
            }
        } else {
            var seenTimes: Set<Int64> = []
            var lastError: Error?
            var explicitGapHit = false
            for t in sampleTimes {
                try Task.checkCancellation()
                do {
                    let frame = try await engine.editedVideoFrameWithOwner(from: standardized, at: t, with: prepared)
                    if frame.isGap {
                        if hasExplicitFrameTime {
                            explicitGapHit = true
                            break
                        }
                        continue
                    }
                    let quantized = Int64((frame.time * 1000.0).rounded())
                    guard seenTimes.insert(quantized).inserted else { continue }
                    let owner = effectiveOwner ?? frame.pictureOwner
                    if useSceneLightSampling {
                        let pair = engine.renderForShotMatchTargetSceneLight(frame.image, with: prepared, at: frame.time, pictureOwner: owner)
                        renderedFrames.append(pair.sceneLight)
                        visionGuides.append(pair.visionGuide)
                        if needsGPUPostScene {
                            sourceFramesForPostScene.append(SourceFrameSample(image: frame.image, time: frame.time, owner: owner))
                        }
                    } else {
                        let rendered = renderSampleImage(
                            frame.image,
                            with: prepared,
                            role: role,
                            referenceMode: referenceMode,
                            time: frame.time,
                            pictureOwner: owner,
                            sourceIsHDR: sourceIsHDR
                        )
                        renderedFrames.append(rendered)
                    }
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
            if explicitGapHit {
                throw LuttyError.message("The selected time falls in a timeline gap. Choose a frame with visible footage.")
            }
            if renderedFrames.isEmpty {
                if hasExplicitFrameTime {
                    throw lastError ?? LuttyError.message("Could not read a visible frame at the requested time.")
                }
                do {
                    let fallback = try await engine.editedVideoFrameWithOwner(from: standardized, at: 0, with: prepared)
                    let owner = effectiveOwner ?? fallback.pictureOwner
                    if useSceneLightSampling {
                        let pair = engine.renderForShotMatchTargetSceneLight(fallback.image, with: prepared, at: fallback.time, pictureOwner: owner)
                        renderedFrames.append(pair.sceneLight)
                        visionGuides.append(pair.visionGuide)
                        if needsGPUPostScene {
                            sourceFramesForPostScene.append(SourceFrameSample(image: fallback.image, time: fallback.time, owner: owner))
                        }
                    } else {
                        renderedFrames.append(renderSampleImage(
                            fallback.image,
                            with: prepared,
                            role: role,
                            referenceMode: referenceMode,
                            time: fallback.time,
                            pictureOwner: owner,
                            sourceIsHDR: sourceIsHDR
                        ))
                    }
                } catch {
                    try Task.checkCancellation()
                    throw lastError ?? error
                }
            }
        }

        let sampled = try extractFrames(
            from: renderedFrames,
            visionGuides: useSceneLightSampling ? visionGuides : nil,
            sourceIsHDR: useSceneLightSampling ? false : sourceIsHDR,
            allowVision: true
        ).filter { !$0.samples.isEmpty }
        let kept = Self.representativeFrames(sampled.map { frame in
            frame.samples.reduce(SIMD3<Double>.zero) { $0 + SIMD3<Double>($1.rgb) } / Double(frame.samples.count)
        }).map { sampled[$0] }
        let stats = Self.pooled(kept)
        if let activeCache, let key = cacheKey, !needsGPUPostScene,
           SourceFingerprint(standardized) == sourceFingerprint,
           let encoded = try? JSONEncoder().encode(stats) {
            try? activeCache.put(encoded, for: key, generation: snapshot?.generation)
        }
        return ExtractedStats(
            stats: stats,
            cacheHit: false,
            gradeHash: gradeHash,
            prepared: prepared,
            sourceIsHDR: sourceIsHDR,
            shotSectionID: effectiveOwner,
            // The second pass measures the same frames.
            sourceFramesForPostScene: sourceFramesForPostScene.isEmpty ? [] : kept.map { sourceFramesForPostScene[$0.index] }
        )
    }

    private func solveSceneReferredURL(
        targetExtracted: ExtractedStats,
        referenceSamples: [ShotMatchSample],
        targetFacesDetected: Int,
        referenceFacesDetected: Int,
        options: ShotMatchOptions,
        referenceMode: ShotMatchReference.Mode = .graded,
        checkSceneMismatch: Bool = true
    ) async throws -> LightMatchSolution {
        let prepared = targetExtracted.prepared
        let stage1 = Self.solveSceneStage1EVAndWB(
            targetSceneSamples: targetExtracted.stats.samples,
            referenceSamples: referenceSamples,
            targetGrade: prepared,
            targetPictureOwner: targetExtracted.shotSectionID,
            targetFacesDetected: targetFacesDetected,
            referenceFacesDetected: referenceFacesDetected,
            options: options,
            referenceMode: referenceMode
        )
        try Task.checkCancellation()

        if referenceMode == .light {
            return Self.finalizeLightMatch(
                rawExposureEV: stage1.rawExposureEV,
                rawWarmth: stage1.rawWarmth,
                rawTint: stage1.rawTint,
                targetPostEVSamples: stage1.postEVDisplaySamples,
                referenceSamples: referenceSamples,
                checkSceneMismatch: checkSceneMismatch
            )
        }

        let stage1Layer = ShotMatchLayer(
            parameters: ShotMatchParameters(
                exposureEV: stage1.exposureEV,
                warmth: stage1.rawWarmth,
                tint: stage1.rawTint
            ),
            options: ShotMatchOptions(strength: 1, toneStrength: 1, colorStrength: 1, skinAware: false)
        )

        let postSamples: [ShotMatchSample]
        if !targetExtracted.sourceFramesForPostScene.isEmpty {
            var renderedPost: [CIImage] = []
            renderedPost.reserveCapacity(targetExtracted.sourceFramesForPostScene.count)
            for frame in targetExtracted.sourceFramesForPostScene {
                try Task.checkCancellation()
                renderedPost.append(engine.renderForShotMatchTargetPostScene(
                    frame.image,
                    with: prepared,
                    sceneMatch: stage1Layer,
                    at: frame.time,
                    pictureOwner: frame.owner,
                    sourceIsHDR: targetExtracted.sourceIsHDR
                ))
            }
            let postStats = try extractProxyStats(
                from: renderedPost,
                sourceIsHDR: targetExtracted.sourceIsHDR,
                allowVision: targetFacesDetected > 0
            )
            postSamples = postStats.samples
        } else {
            // Fast, pixel-exact CPU mirror of `developScene` when there is no spatial bloom or lens correction.
            let effectiveGrade = Self.gradeForSceneDevelopment(prepared, pictureOwner: targetExtracted.shotSectionID)
            let dev = SceneDevelopment(
                grade: effectiveGrade.grade,
                auto: effectiveGrade.auto,
                shotMatch: stage1Layer,
                rendersDisplay: true
            )
            postSamples = targetExtracted.stats.samples.map { sample in
                let encoded = dev.renderDisplayFromGamutSceneLight(sample.rgb)
                return ShotMatchSample(rgb: ColourReference.linear(encoded), skinWeight: sample.skinWeight)
            }
        }

        let parameters = Self.solveStage2CurveAndMKL(
            exposureEV: stage1.exposureEV,
            warmth: stage1.rawWarmth,
            tint: stage1.rawTint,
            targetPostSamples: postSamples,
            referenceSamples: referenceSamples,
            targetFacesDetected: targetFacesDetected,
            referenceFacesDetected: referenceFacesDetected,
            options: options
        )
        return LightMatchSolution(parameters: parameters, skippedReason: nil)
    }

    private func renderSampleImage(
        _ image: CIImage,
        with grade: Grade,
        role: ShotMatchSampleRole,
        referenceMode: ShotMatchReference.Mode?,
        time: Double?,
        pictureOwner: UUID?,
        sourceIsHDR: Bool = false
    ) -> CIImage {
        switch role {
        case .target:
            return engine.renderForShotMatchTarget(
                image,
                with: grade,
                at: time,
                pictureOwner: pictureOwner,
                sourceIsHDR: sourceIsHDR
            )
        case .reference:
            return engine.renderForShotMatchReference(
                image,
                with: grade,
                mode: referenceMode ?? .graded,
                at: time,
                pictureOwner: pictureOwner,
                sourceIsHDR: sourceIsHDR
            )
        }
    }

    /// Representative interior timestamps for a video reference (matching `ShotMatcher`'s sampling plan),
    /// ordered with the middle interior sample first so previews avoid black fade-in frames at `t = 0`.
    package static func representativeVideoSampleTimes(
        url: URL,
        grade: Grade,
        shotSectionID: UUID? = nil
    ) async throws -> [Double] {
        let plan = try await videoSamplePlan(url: url, grade: grade, shotSectionID: shotSectionID)
        guard !plan.times.isEmpty else { return [0] }
        let mid = plan.times.count / 2
        var ordered = [plan.times[mid]]
        for index in plan.times.indices where index != mid {
            ordered.append(plan.times[index])
        }
        return ordered
    }

    private func resolveVideoSamplePlan(
        url: URL,
        grade: Grade,
        shotSectionID: UUID?
    ) async throws -> (spanStart: Double, spanEnd: Double, times: [Double]) {
        try await Self.videoSamplePlan(url: url, grade: grade, shotSectionID: shotSectionID)
    }

    private static func videoSamplePlan(
        url: URL,
        grade: Grade,
        shotSectionID: UUID?
    ) async throws -> (spanStart: Double, spanEnd: Double, times: [Double]) {
        let info = try await GradeEngine.videoInfo(url)
        var spanStart = 0.0
        var spanEnd = grade.timeline.duration(sourceDuration: info.duration)

        if let shotSectionID {
            let timeline = try await VideoFrameTimeline.load(from: url)
            let segments = grade.timeline.hasRetimeEdits
                ? try await timeline.retimedSegments(for: grade.timeline)
                : try await timeline.snappedSegments(for: grade.timeline)
            let matching = segments.filter { !$0.isGap && $0.sectionID == shotSectionID }
            if let first = matching.first, let last = matching.last, last.end > first.start {
                spanStart = first.start
                spanEnd = last.end
            }
        }

        let spanDuration = max(0, spanEnd - spanStart)
        guard spanDuration > 1e-4 else {
            return (spanStart, spanEnd, [spanStart])
        }
        let count = Int(min(5, max(1, (info.fps * spanDuration * 0.8).rounded(.up))))
        let times = (0..<count).map { index -> Double in
            let fraction = count == 1 ? 0.5 : 0.1 + 0.8 * Double(index) / Double(count - 1)
            return spanStart + spanDuration * fraction
        }
        return (spanStart, spanEnd, times)
    }

    // MARK: - Proxy Extraction

    private func extractProxyStats(
        from images: [CIImage],
        visionGuides: [CIImage]? = nil,
        sourceIsHDR: Bool = false,
        allowVision: Bool
    ) throws -> ShotMatchFrameStats {
        let frames = try extractFrames(from: images, visionGuides: visionGuides, sourceIsHDR: sourceIsHDR, allowVision: allowVision)
        return Self.pooled(frames)
    }

    /// The samples of one of the given pictures.
    private struct SampledFrame {
        let index: Int
        let samples: [ShotMatchSample]
        let faces: Int
        let usedVision: Bool
    }

    private static func pooled(_ frames: [SampledFrame]) -> ShotMatchFrameStats {
        ShotMatchFrameStats(
            frameCount: frames.count,
            facesDetected: frames.map(\.faces).max() ?? 0,
            usedVisionFaces: frames.contains(where: \.usedVision),
            samples: frames.flatMap(\.samples)
        )
    }

    /// The positions of the frames that stand for a clip, given each frame's mean linear colour. Leaves out black frames
    /// when others have light, and one frame whose brightness or colour is unlike all the others, such as a flash. Never
    /// leaves out every frame.
    static func representativeFrames(_ means: [SIMD3<Double>]) -> [Int] {
        func light(_ index: Int) -> Double { max(0, ShotMatchOklab.luma(means[index])) }
        // Black, and at least two stops under the brightest frame, so a dim shot keeps all its frames.
        let brightest = means.indices.map(light).max() ?? 0
        let lit = means.indices.filter { light($0) >= min(0.002, brightest / 4) }
        guard lit.count >= 3 else { return lit }

        // Brightness, red to green and blue to green, all in stops. The offset steadies the ratios of a missing primary.
        let stops = lit.map { index -> SIMD3<Double> in
            let mean = means[index], offset = 0.05 * light(index) + 1e-6
            func level(_ value: Double) -> Double { log2(max(0, value) + offset) }
            return SIMD3(level(light(index)), level(mean.x) - level(mean.y), level(mean.z) - level(mean.y))
        }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        var odd: Set<Int> = []
        for axis in 0..<3 {
            let values = stops.map { $0[axis] }
            let middle = median(values)
            let distances = values.map { abs($0 - middle) }
            // 3.5 robust standard deviations, and at least a stop, so ordinary changes of light count.
            let limit = max(1, 3.5 * 1.4826 * median(distances))
            for position in values.indices where distances[position] > limit { odd.insert(position) }
        }
        // Two or more odd frames are another part of the shot.
        guard odd.count == 1, let stray = odd.first else { return lit }
        return lit.indices.filter { $0 != stray }.map { lit[$0] }
    }

    private func extractFrames(
        from images: [CIImage],
        visionGuides: [CIImage]?,
        sourceIsHDR: Bool,
        allowVision: Bool
    ) throws -> [SampledFrame] {
        guard !images.isEmpty else { return [] }
        let perFrameBudget = images.count > 1
            ? max(Self.minVideoPerFrameSamples, Self.maxStoredSamples / images.count)
            : Self.maxStoredSamples
        var frames: [SampledFrame] = []
        frames.reserveCapacity(images.count)

        for (frameIndex, image) in images.enumerated() {
            try Task.checkCancellation()
            let extent = image.extent
            let longEdge = max(extent.width, extent.height)
            guard !extent.isInfinite, extent.width >= 1, extent.height >= 1, longEdge.isFinite else { continue }
            let scale = min(1, Self.maxProxyLongEdge / longEdge)
            let width = max(1, Int((extent.width * scale).rounded()))
            let height = max(1, Int((extent.height * scale).rounded()))
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)

            func scaledProxy(for source: CIImage) -> CIImage {
                let srcExtent = source.extent
                var p = source.transformed(by: CGAffineTransform(translationX: -srcExtent.minX, y: -srcExtent.minY))
                if scale < 1 {
                    p = p.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                        "inputScale": Double(height) / srcExtent.height,
                        "inputAspectRatio": (Double(width) / srcExtent.width) / (Double(height) / srcExtent.height),
                    ]).cropped(to: bounds)
                } else {
                    p = p.cropped(to: bounds)
                }
                return p
            }

            let proxy = scaledProxy(for: image)

            // Render to Rec.709 float32 bitmap and decode with the exact same `from709` as `ShotMatchKernel`.
            var rgba = [Float](repeating: 0, count: width * height * 4)
            rgba.withUnsafeMutableBytes { buffer in
                engine.context.render(
                    proxy,
                    toBitmap: buffer.baseAddress!,
                    rowBytes: width * 4 * MemoryLayout<Float>.size,
                    bounds: bounds,
                    format: .RGBAf,
                    colorSpace: GradeEngine.rec709
                )
            }

            try Task.checkCancellation()

            let pixelCount = width * height
            var linearPixels = [SIMD3<Float>](repeating: .zero, count: pixelCount)
            var validMask = [Bool](repeating: false, count: pixelCount)
            for i in 0..<pixelCount {
                let base = i * 4
                let alpha = rgba[base + 3]
                guard alpha > 0.01 else { continue }
                let enc = SIMD3<Float>(rgba[base] / alpha, rgba[base + 1] / alpha, rgba[base + 2] / alpha)
                let lin = sourceIsHDR
                    ? HDRToneMapping.extendedLinear(working: enc, sourceIsHDR: true)
                    : ColourReference.linear(enc)
                if lin.x.isFinite, lin.y.isFinite, lin.z.isFinite {
                    linearPixels[i] = lin
                    validMask[i] = true
                }
            }

            let visionSource: CIImage = (visionGuides.flatMap { frameIndex < $0.count ? scaledProxy(for: $0[frameIndex]) : nil }) ?? proxy
            let cgImage: CGImage? = allowVision && min(width, height) >= VisionSkinMasker.minimumVisionDimension
                ? engine.context.createCGImage(visionSource, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
                : nil
            let skinMask = VisionSkinMasker.buildMask(
                cgImage: cgImage,
                linearPixels: linearPixels,
                width: width,
                height: height,
                allowVision: allowVision
            )

            // Deterministically 2D stratified-grid subsample valid pixels to fit the frame budget,
            // eliminating 1D linear stride column aliasing on 256x256 and video frames.
            let sampledIndices = Self.stratifiedSampleIndices(
                width: width,
                height: height,
                validMask: validMask,
                budget: perFrameBudget
            )
            frames.append(SampledFrame(
                index: frameIndex,
                samples: sampledIndices.map { ShotMatchSample(rgb: linearPixels[$0], skinWeight: skinMask.weights[$0]) },
                faces: skinMask.facesDetected,
                usedVision: skinMask.usedVisionFaces
            ))
        }
        return frames
    }

    /// Deterministic 2D stratified grid sampler over `(width, height)` with Kronecker/R2 intra-cell jitter.
    static func stratifiedSampleIndices(
        width: Int,
        height: Int,
        validMask: [Bool],
        budget: Int
    ) -> [Int] {
        let pixelCount = width * height
        guard width > 0, height > 0, validMask.count == pixelCount, budget > 0 else { return [] }
        var validCount = 0
        for isValid in validMask where isValid { validCount += 1 }
        guard validCount > 0 else { return [] }

        if validCount <= budget {
            var all: [Int] = []
            all.reserveCapacity(validCount)
            for i in 0..<pixelCount where validMask[i] { all.append(i) }
            return all
        }

        let aspect = Double(width) / Double(height)
        var cols = max(1, min(width, Int((Double(budget) * aspect).squareRoot().rounded())))
        var rows = max(1, min(height, Int((Double(budget) / Double(cols)).rounded())))
        while cols * rows < budget && (cols < width || rows < height) {
            if cols < width && (rows >= height || Double(cols) / Double(rows) <= aspect) {
                cols += 1
            } else if rows < height {
                rows += 1
            } else {
                break
            }
        }

        var indices: [Int] = []
        indices.reserveCapacity(cols * rows)
        for cy in 0..<rows {
            let y0 = (cy * height) / rows
            let y1 = max(y0 + 1, ((cy + 1) * height) / rows)
            let cellH = y1 - y0
            for cx in 0..<cols {
                let x0 = (cx * width) / cols
                let x1 = max(x0 + 1, ((cx + 1) * width) / cols)
                let cellW = x1 - x0
                let u = (Double(cy) * 0.7548776662466927 + Double(cx) * 0.5698402909980532 + 0.5)
                    .truncatingRemainder(dividingBy: 1.0)
                let v = (Double(cx) * 0.7548776662466927 + Double(cy) * 0.3819660112501051 + 0.5)
                    .truncatingRemainder(dividingBy: 1.0)
                let px = min(x1 - 1, x0 + Int(u * Double(cellW)))
                let py = min(y1 - 1, y0 + Int(v * Double(cellH)))
                let candidate = py * width + px
                if validMask[candidate] {
                    indices.append(candidate)
                } else {
                    var found: Int?
                    outer: for yy in y0..<y1 {
                        let rowStart = yy * width
                        for xx in x0..<x1 {
                            let idx = rowStart + xx
                            if validMask[idx] {
                                found = idx
                                break outer
                            }
                        }
                    }
                    if let found { indices.append(found) }
                }
            }
        }
        return indices
    }

    // MARK: - Pure-Math Core Solver (internal, testable without images)

    /// Shared output of the display and scene-referred solve paths.
    struct LightMatchSolution: Equatable, Sendable {
        let parameters: ShotMatchParameters
        let skippedReason: String?
    }

    struct SceneStage1Solution: Sendable {
        let rawExposureEV: Double
        let exposureEV: Double
        let rawWarmth: Double
        let rawTint: Double
        let postEVDisplaySamples: [ShotMatchSample]
    }

    /// Single shared rule for `.light` mode across display and scene-referred URL and in-memory paths:
    /// caps exposure, warmth and tint, checks whether the scenes are too different, and leaves the
    /// tone curve, colour transfer and split-tone zones at identity.
    static func finalizeLightMatch(
        rawExposureEV: Double,
        rawWarmth: Double,
        rawTint: Double,
        targetPostEVSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample],
        checkSceneMismatch: Bool = true
    ) -> LightMatchSolution {
        guard !targetPostEVSamples.isEmpty, !referenceSamples.isEmpty else {
            return LightMatchSolution(parameters: .identity, skippedReason: ShotMatchLightLimits.nothingToCompareReason)
        }
        let exposureEV = clamp(rawExposureEV, to: -ShotMatchLightLimits.maxExposureEV...ShotMatchLightLimits.maxExposureEV)
        let warmth = clamp(rawWarmth, to: -ShotMatchLightLimits.maxWarmth...ShotMatchLightLimits.maxWarmth)
        let tint = clamp(rawTint, to: -ShotMatchLightLimits.maxTint...ShotMatchLightLimits.maxTint)

        if checkSceneMismatch {
            let wbGains = ShotMatchParameters.whiteBalanceGains(warmth: warmth, tint: tint)
            var targetPostWB: [ShotMatchSample] = []
            targetPostWB.reserveCapacity(targetPostEVSamples.count)
            for s in targetPostEVSamples {
                targetPostWB.append(ShotMatchSample(rgb: s.rgb * wbGains, skinWeight: s.skinWeight))
            }
            if isSceneTooDifferentForLightMatch(
                rawExposureEV: rawExposureEV,
                rawWarmth: rawWarmth,
                rawTint: rawTint,
                targetPostSamples: targetPostWB,
                referenceSamples: referenceSamples
            ) {
                return LightMatchSolution(
                    parameters: .identity,
                    skippedReason: ShotMatchLightLimits.differentSceneReason
                )
            }
        }

        return LightMatchSolution(
            parameters: ShotMatchParameters(exposureEV: exposureEV, warmth: warmth, tint: tint),
            skippedReason: nil
        )
    }

    /// Decides from the measurements already taken whether two pictures are too different for Match Light.
    static func isSceneTooDifferentForLightMatch(
        rawExposureEV: Double,
        rawWarmth: Double,
        rawTint: Double,
        targetPostSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample]
    ) -> Bool {
        if !rawExposureEV.isFinite || abs(rawExposureEV) > ShotMatchLightLimits.sceneMismatchExposureEV {
            return true
        }
        if !rawWarmth.isFinite || abs(rawWarmth) > ShotMatchLightLimits.sceneMismatchWarmth {
            return true
        }
        if !rawTint.isFinite || abs(rawTint) > ShotMatchLightLimits.sceneMismatchTint {
            return true
        }
        return colourOverlap(targetSamples: targetPostSamples, referenceSamples: referenceSamples)
            < ShotMatchLightLimits.minColourOverlap
    }

    /// Histogram intersection (`0...1`) of two pictures' Oklab neutral-and-hue distributions.
    static func colourOverlap(
        targetSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample]
    ) -> Double {
        guard let tgtHist = colourHistogram(targetSamples),
              let refHist = colourHistogram(referenceSamples) else {
            return 0
        }
        var intersection = 0.0
        for i in 0..<tgtHist.count {
            intersection += min(tgtHist[i], refHist[i])
        }
        return intersection
    }

    /// Soft 9-bin Oklab chromaticity histogram: bin 0 is neutral (`relativeChroma <= 0.04...0.10`),
    /// bins 1...8 are 45-degree hue sectors.
    private static func colourHistogram(_ samples: [ShotMatchSample]) -> [Double]? {
        let hueBins = 8
        func accumulate(minLuminance: Double) -> (bins: [Double], total: Double, count: Int) {
            var bins = [Double](repeating: 0, count: 1 + hueBins)
            var total = 0.0
            var count = 0
            for s in samples {
                let rgb = SIMD3<Double>(Double(s.rgb.x), Double(s.rgb.y), Double(s.rgb.z))
                let y = ShotMatchOklab.luma(rgb)
                guard y.isFinite, y >= minLuminance, rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { continue }
                let lab = ShotMatchOklab.linearToOklab(rgb)
                guard lab.x.isFinite, lab.y.isFinite, lab.z.isFinite else { continue }
                count += 1
                let chroma = hypot(lab.y, lab.z)
                let relativeChroma = chroma / max(lab.x, 0.05)
                let wNeutral = 1.0 - smoothstep(0.04, 0.10, relativeChroma)
                bins[0] += wNeutral
                let wChroma = 1.0 - wNeutral
                if wChroma > 0 {
                    var angle = atan2(lab.z, lab.y) / (2.0 * .pi)
                    if angle < 0 { angle += 1.0 }
                    let pos = angle * Double(hueBins)
                    let idx = max(0, Int(floor(pos)))
                    let bin0 = idx % hueBins
                    let bin1 = (bin0 + 1) % hueBins
                    let frac = min(1.0, max(0.0, pos - floor(pos)))
                    bins[1 + bin0] += wChroma * (1.0 - frac)
                    bins[1 + bin1] += wChroma * frac
                }
                total += 1.0
            }
            return (bins, total, count)
        }
        var acc = accumulate(minLuminance: 0.005)
        if acc.count < 16 {
            acc = accumulate(minLuminance: 1e-4)
        }
        guard acc.total > 0 else { return nil }
        return acc.bins.map { $0 / acc.total }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    /// Solves Exposure EV -> Bradford WB (`warmth`, `tint`) -> 7-knot PCHIP L curve -> regularized 2x2 Oklab MKL
    /// with optional Vision-face skin weighting (display-referred single-stage path).
    static func solve(
        targetSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample],
        targetFacesDetected: Int = 0,
        referenceFacesDetected: Int = 0,
        options: ShotMatchOptions = ShotMatchOptions(),
        referenceMode: ShotMatchReference.Mode = .graded,
        checkSceneMismatch: Bool = true
    ) -> ShotMatchParameters {
        solveWithOutcome(
            targetSamples: targetSamples,
            referenceSamples: referenceSamples,
            targetFacesDetected: targetFacesDetected,
            referenceFacesDetected: referenceFacesDetected,
            options: options,
            referenceMode: referenceMode,
            checkSceneMismatch: checkSceneMismatch
        ).parameters
    }

    static func solveWithOutcome(
        targetSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample],
        targetFacesDetected: Int = 0,
        referenceFacesDetected: Int = 0,
        options: ShotMatchOptions = ShotMatchOptions(),
        referenceMode: ShotMatchReference.Mode = .graded,
        checkSceneMismatch: Bool = true
    ) -> LightMatchSolution {
        guard !targetSamples.isEmpty, !referenceSamples.isEmpty else {
            return LightMatchSolution(parameters: .identity, skippedReason: referenceMode == .light
                ? ShotMatchLightLimits.nothingToCompareReason : nil)
        }

        // Step A: Exposure EV (5%–95% trimmed log2 luminance excluding deep shadows < 0.005 and highlights > 0.92).
        let logYTgt = trimmedLog2Luminance(targetSamples)
        let logYRef = trimmedLog2Luminance(referenceSamples)
        let rawEV = (logYRef.isFinite && logYTgt.isFinite) ? (logYRef - logYTgt) : 0
        let evRange = referenceMode == .light
            ? -ShotMatchLightLimits.maxExposureEV...ShotMatchLightLimits.maxExposureEV
            : ShotMatchParameters.exposureRange
        let exposureEV = clamp(rawEV, to: evRange)
        let evGain = Float(exp2(exposureEV))

        // Apply solved exposure to target samples ahead of Step B.
        var postEVTarget: [ShotMatchSample] = []
        postEVTarget.reserveCapacity(targetSamples.count)
        for s in targetSamples {
            postEVTarget.append(ShotMatchSample(rgb: s.rgb * evGain, skinWeight: s.skinWeight))
        }

        // Step B: White balance from neutral/achromatic and (outside `.light` mode) global scene illuminant cues
        // (post-WB `skinProtection` preserves skin hues along the natural melanin vector without
        // letting cross-subject skin complexion ratios cast neutral backgrounds).
        let tgtChromaSummary = chromaticitySummary(postEVTarget, excludeVisionSkin: targetFacesDetected > 0)
        let refChromaSummary = chromaticitySummary(referenceSamples, excludeVisionSkin: referenceFacesDetected > 0)

        let (warmth, tint) = solveStepBWhiteBalance(
            target: tgtChromaSummary,
            reference: refChromaSummary,
            allowFallback: referenceMode != .light
        )

        if referenceMode == .light {
            return finalizeLightMatch(
                rawExposureEV: rawEV,
                rawWarmth: warmth,
                rawTint: tint,
                targetPostEVSamples: postEVTarget,
                referenceSamples: referenceSamples,
                checkSceneMismatch: checkSceneMismatch
            )
        }

        let wbGains = ShotMatchParameters.whiteBalanceGains(warmth: warmth, tint: tint)

        // Apply solved WB to target samples ahead of Steps C and D so curves and MKL match the kernel's input.
        var postWBTarget: [ShotMatchSample] = []
        postWBTarget.reserveCapacity(postEVTarget.count)
        for s in postEVTarget {
            postWBTarget.append(ShotMatchSample(rgb: s.rgb * wbGains, skinWeight: s.skinWeight))
        }

        let parameters = solveStage2CurveAndMKL(
            exposureEV: exposureEV,
            warmth: warmth,
            tint: tint,
            targetPostSamples: postWBTarget,
            referenceSamples: referenceSamples,
            targetFacesDetected: targetFacesDetected,
            referenceFacesDetected: referenceFacesDetected,
            options: options
        )
        return LightMatchSolution(parameters: parameters, skippedReason: nil)
    }

    /// Stage 1 of the `rendersScene` split: measures pre-curve scene light aligned with any pre-existing
    /// `grade.picture` (`exposure`/`warmth`/`tint`/`contrast`/`highlights`/`shadows`), `autoBias`,
    /// `shotGrades.pictureDelta`, and `sceneLookGain`, and solves scene-referred EV & WB by inverting the
    /// matching `SceneDevelopment` curve onto the reference's display luminance.
    static func solveSceneStage1EVAndWB(
        targetSceneSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample],
        targetGrade: Grade,
        targetPictureOwner: UUID?,
        targetFacesDetected: Int,
        referenceFacesDetected: Int,
        options: ShotMatchOptions,
        referenceMode: ShotMatchReference.Mode = .graded
    ) -> SceneStage1Solution {
        guard !targetSceneSamples.isEmpty, !referenceSamples.isEmpty else {
            return SceneStage1Solution(rawExposureEV: 0, exposureEV: 0, rawWarmth: 0, rawTint: 0, postEVDisplaySamples: [])
        }
        let effective = gradeForSceneDevelopment(targetGrade, pictureOwner: targetPictureOwner)
        let baseDev = SceneDevelopment(grade: effective.grade, auto: effective.auto, shotMatch: nil, rendersDisplay: true)
        let black = baseDev.black
        let existingSceneGains = baseDev.pictureGains

        // Apply Auto veiling black and pre-existing scene gains (Picture exposure/warmth/tint, autoBias,
        // shotGrades.pictureDelta, and sceneLookGain) so Stage 1 samples sit at the exact insertion point
        // of `matchGains` inside `developScene` (which multiplies `matchGains * existingSceneGains`).
        var preMatchScene: [ShotMatchSample] = []
        preMatchScene.reserveCapacity(targetSceneSamples.count)
        for s in targetSceneSamples {
            var rgb = s.rgb
            if black > 0 {
                let shadow = simd_max(.zero, SIMD3<Float>(repeating: 1) - rgb / 0.18)
                rgb = simd_max(.zero, rgb - black * shadow * shadow)
            }
            rgb *= existingSceneGains
            preMatchScene.append(ShotMatchSample(rgb: rgb, skinWeight: s.skinWeight))
        }

        let evRange = referenceMode == .light
            ? -ShotMatchLightLimits.maxExposureEV...ShotMatchLightLimits.maxExposureEV
            : ShotMatchParameters.exposureRange

        func solveExposureEV(using dev: SceneDevelopment) -> (raw: Double, clamped: Double) {
            let lutCount = 256
            let lutMax: Float = 0.95
            var invLUT = [Double](repeating: 0, count: lutCount + 1)
            for i in 0...lutCount {
                let yDisp = lutMax * Float(i) / Float(lutCount)
                invLUT[i] = Double(dev.inverseSceneLuminance(for: yDisp))
            }
            func inverseScene(_ yDisp: Double) -> Double {
                let clamped = min(Double(lutMax), max(0.0, yDisp))
                let pos = (clamped / Double(lutMax)) * Double(lutCount)
                let idx = min(lutCount - 1, max(0, Int(floor(pos))))
                let frac = pos - Double(idx)
                return invLUT[idx] + (invLUT[idx + 1] - invLUT[idx]) * frac
            }

            let minSceneLuma = max(1e-4, inverseScene(0.005))
            let maxSceneLuma = max(minSceneLuma * 2.0, inverseScene(0.92))
            let logYTgtScene = trimmedLog2Luminance(preMatchScene, minLuminance: minSceneLuma, maxLuminance: maxSceneLuma)

            var refSceneLogs: [Double] = []
            refSceneLogs.reserveCapacity(referenceSamples.count)
            for s in referenceSamples {
                let y = 0.2126 * Double(s.rgb.x) + 0.7152 * Double(s.rgb.y) + 0.0722 * Double(s.rgb.z)
                if y >= 0.005 && y <= 0.92 {
                    let yScene = inverseScene(y)
                    if yScene > 1e-6 && yScene.isFinite {
                        refSceneLogs.append(log2(yScene))
                    }
                }
            }
            if refSceneLogs.count < 16 {
                refSceneLogs.removeAll(keepingCapacity: true)
                for s in referenceSamples {
                    let y = 0.2126 * Double(s.rgb.x) + 0.7152 * Double(s.rgb.y) + 0.0722 * Double(s.rgb.z)
                    if y > 1e-4 && y.isFinite {
                        let yScene = inverseScene(min(Double(lutMax), y))
                        if yScene > 1e-6 && yScene.isFinite {
                            refSceneLogs.append(log2(yScene))
                        }
                    }
                }
            }
            let logYRefScene: Double
            if refSceneLogs.isEmpty {
                logYRefScene = 0
            } else {
                refSceneLogs.sort()
                let lo = Int((Double(refSceneLogs.count - 1) * 0.05).rounded(.down))
                let hi = max(lo, Int((Double(refSceneLogs.count - 1) * 0.95).rounded(.up)))
                var sum = 0.0
                for i in lo...hi { sum += refSceneLogs[i] }
                logYRefScene = sum / Double(hi - lo + 1)
            }

            let rawEV = (logYRefScene.isFinite && logYTgtScene.isFinite) ? (logYRefScene - logYTgtScene) : 0
            return (rawEV, clamp(rawEV, to: evRange))
        }

        // Invert `baseDev` (which already includes effective `grade.picture` contrast/highlights/shadows,
        // `autoBias`, `shotGrades.pictureDelta`, and `sceneLookGain`), then refine once if the solved EV
        // shifts `SceneDevelopment.shape.white` (via `lowestGain < 1`).
        var solvedEV = solveExposureEV(using: baseDev)
        let provisionalLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: solvedEV.clamped),
            options: ShotMatchOptions(strength: 1, toneStrength: 1, colorStrength: 1, skinAware: false)
        )
        let refinedDev = SceneDevelopment(
            grade: effective.grade,
            auto: effective.auto,
            shotMatch: provisionalLayer,
            rendersDisplay: true
        )
        if abs(refinedDev.shape.white - baseDev.shape.white) > 1e-3 {
            solvedEV = solveExposureEV(using: refinedDev)
        }
        // Render post-EV target scene samples through `activeDev` into the same display-linear Rec.709
        // domain as `referenceSamples` so Stage 1 WB accounts for `SceneRendering` shoulder compression,
        // `grade.picture` contrast/highlights/shadows/warmth/tint, and `sceneLookGain` without mismatch.
        let activeDev = SceneDevelopment(
            grade: effective.grade,
            auto: effective.auto,
            shotMatch: ShotMatchLayer(
                parameters: ShotMatchParameters(exposureEV: solvedEV.clamped),
                options: ShotMatchOptions(strength: 1, toneStrength: 1, colorStrength: 1, skinAware: false)
            ),
            rendersDisplay: true
        )
        var postEVDisplay: [ShotMatchSample] = []
        postEVDisplay.reserveCapacity(targetSceneSamples.count)
        for s in targetSceneSamples {
            let encoded = activeDev.renderDisplayFromGamutSceneLight(s.rgb)
            postEVDisplay.append(ShotMatchSample(rgb: ColourReference.linear(encoded), skinWeight: s.skinWeight))
        }
        let tgtChromaSummary = chromaticitySummary(postEVDisplay, excludeVisionSkin: targetFacesDetected > 0)
        let refChromaSummary = chromaticitySummary(referenceSamples, excludeVisionSkin: referenceFacesDetected > 0)

        let (warmth, tint) = solveStepBWhiteBalance(
            target: tgtChromaSummary,
            reference: refChromaSummary,
            allowFallback: referenceMode != .light
        )
        return SceneStage1Solution(
            rawExposureEV: solvedEV.raw,
            exposureEV: solvedEV.clamped,
            rawWarmth: warmth,
            rawTint: tint,
            postEVDisplaySamples: postEVDisplay
        )
    }

    /// Stage 2 (shared by display-referred after EV/WB and `rendersScene` after `renderScene`):
    /// solves the 7-knot PCHIP lightness curve and regularized 2x2 Oklab MKL chroma map.
    static func solveStage2CurveAndMKL(
        exposureEV: Double,
        warmth: Double,
        tint: Double,
        targetPostSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample],
        targetFacesDetected: Int,
        referenceFacesDetected: Int,
        options: ShotMatchOptions
    ) -> ShotMatchParameters {
        guard !targetPostSamples.isEmpty, !referenceSamples.isEmpty else {
            return ShotMatchParameters(exposureEV: exposureEV, warmth: warmth, tint: tint)
        }

        var tgtOklab: [SIMD3<Double>] = []
        tgtOklab.reserveCapacity(targetPostSamples.count)
        var tgtSkinWeights: [Double] = []
        tgtSkinWeights.reserveCapacity(targetPostSamples.count)
        var tgtSkinSum = 0.0
        for s in targetPostSamples {
            let lab = ShotMatchOklab.linearToOklab(SIMD3<Double>(Double(s.rgb.x), Double(s.rgb.y), Double(s.rgb.z)))
            tgtOklab.append(lab)
            let w = Double(s.skinWeight)
            tgtSkinWeights.append(w)
            tgtSkinSum += w
        }

        var refOklab: [SIMD3<Double>] = []
        refOklab.reserveCapacity(referenceSamples.count)
        var refSkinWeights: [Double] = []
        refSkinWeights.reserveCapacity(referenceSamples.count)
        var refSkinSum = 0.0
        for s in referenceSamples {
            let lab = ShotMatchOklab.linearToOklab(SIMD3<Double>(Double(s.rgb.x), Double(s.rgb.y), Double(s.rgb.z)))
            refOklab.append(lab)
            let w = Double(s.skinWeight)
            refSkinWeights.append(w)
            refSkinSum += w
        }

        // Step C: 7-knot monotonic PCHIP tone curve on diffuse Oklab L quantiles
        // (excluding crushed blacks, clipped channels, and HDR speculars).
        let tgtLQuantiles = diffuseLightnessQuantiles(tgtOklab, samples: targetPostSamples)
        let refLQuantiles = diffuseLightnessQuantiles(refOklab, samples: referenceSamples)
        let toneCurveL = ShotMatchPCHIP.fitUniformToneCurve(
            targetQuantiles: tgtLQuantiles,
            referenceQuantiles: refLQuantiles,
            slopeRange: ShotMatchParameters.toneCurveSlopeRange
        )

        // Step D: Regularized 2x2 Oklab MKL chroma transfer with optional Vision-face skin weighting.
        let tgtSkinFraction = tgtSkinSum / Double(max(1, targetPostSamples.count))
        let refSkinFraction = refSkinSum / Double(max(1, referenceSamples.count))
        let tgtHasVisionSkin = targetFacesDetected > 0 && tgtSkinFraction >= 0.005
        let refHasVisionSkin = referenceFacesDetected > 0 && refSkinFraction >= 0.005
        let bothHaveVisionSkin = options.skinAware && tgtHasVisionSkin && refHasVisionSkin

        var skinCenterLab = ShotMatchParameters.defaultSkinCenterLab
        var skinWeightScore = 0.0
        let tgtWeights: [Double]
        let refWeights: [Double]
        if options.skinAware {
            if bothHaveVisionSkin {
                // Both frames have Vision-detected faces: up-weight skin 2.5x so the linear map aligns skin accurately.
                tgtWeights = tgtSkinWeights.map { 1.0 + 1.5 * $0 }
                refWeights = refSkinWeights.map { 1.0 + 1.5 * $0 }
                let refSkinMean = weightedMeanLab(refOklab, weights: refSkinWeights)
                skinCenterLab = [refSkinMean.x, refSkinMean.y, refSkinMean.z]
                let support = max(tgtSkinFraction, refSkinFraction)
                skinWeightScore = min(1.0, max(0.25, support * 4.0))
            } else if tgtHasVisionSkin {
                // Only target has Vision-detected faces: down-weight skin so background matching doesn't pull skin off-axis.
                tgtWeights = tgtSkinWeights.map { max(0.25, 1.0 - 0.75 * $0) }
                refWeights = [Double](repeating: 1.0, count: refOklab.count)
                let tgtSkinMean = weightedMeanLab(tgtOklab, weights: tgtSkinWeights)
                skinCenterLab = [tgtSkinMean.x, tgtSkinMean.y, tgtSkinMean.z]
                skinWeightScore = min(1.0, max(0.25, tgtSkinFraction * 4.0))
            } else {
                tgtWeights = [Double](repeating: 1.0, count: tgtOklab.count)
                refWeights = [Double](repeating: 1.0, count: refOklab.count)
            }
        } else {
            tgtWeights = [Double](repeating: 1.0, count: tgtOklab.count)
            refWeights = [Double](repeating: 1.0, count: refOklab.count)
        }

        let (meanSrc, covSrc) = weightedChromaMoments(tgtOklab, weights: tgtWeights, samples: targetPostSamples)
        let (meanRef, covRef) = weightedChromaMoments(refOklab, weights: refWeights, samples: referenceSamples)
        let mkl = ShotMatchMKL.solve(
            sourceCovariance: covSrc,
            referenceCovariance: covRef,
            eigenvalueRange: ShotMatchParameters.mklEigenvalueRange
        )

        let splitToneZones = solveSplitToneZones(
            tgtOklab: tgtOklab,
            tgtWeights: tgtWeights,
            targetPostSamples: targetPostSamples,
            refOklab: refOklab,
            refWeights: refWeights,
            referenceSamples: referenceSamples,
            toneCurveL: toneCurveL,
            globalMeanSrc: meanSrc,
            globalCovSrc: covSrc,
            globalMeanRef: meanRef,
            globalCovRef: covRef,
            globalMKL: mkl
        )

        return ShotMatchParameters(
            exposureEV: exposureEV,
            warmth: warmth,
            tint: tint,
            contrast: 0,
            toneCurveL: toneCurveL,
            mklMatrix: mkl.rowMajor,
            meanSrcAB: [meanSrc.x, meanSrc.y],
            meanRefAB: [meanRef.x, meanRef.y],
            splitToneZones: splitToneZones,
            skinCenterLab: skinCenterLab,
            skinWeight: skinWeightScore
        )
    }

    private struct ZoneMomentsSummary {
        let mean: SIMD2<Double>
        let covariance: ShotMatchMatrix2x2
        let totalWeight: Double
        let effectiveCount: Double
    }

    /// Solves 3-zone (shadows, midtones, highlights) Oklab MKL transforms using smooth partition-of-unity `L`
    /// weights, shrinking sparse zones smoothly toward the global moments so single-tone images never invent casts.
    private static func solveSplitToneZones(
        tgtOklab: [SIMD3<Double>],
        tgtWeights: [Double],
        targetPostSamples: [ShotMatchSample],
        refOklab: [SIMD3<Double>],
        refWeights: [Double],
        referenceSamples: [ShotMatchSample],
        toneCurveL: [Double],
        globalMeanSrc: SIMD2<Double>,
        globalCovSrc: ShotMatchMatrix2x2,
        globalMeanRef: SIMD2<Double>,
        globalCovRef: ShotMatchMatrix2x2,
        globalMKL: ShotMatchMatrix2x2
    ) -> ShotMatchSplitToneZones {
        let curveSpline = ShotMatchPCHIP(
            x: ShotMatchParameters.toneCurveKnotPositions,
            y: toneCurveL,
            slopeRange: ShotMatchParameters.toneCurveSlopeRange
        )

        var totalValidTgtW = 0.0
        var tgtZoneWeightsS = [Double](repeating: 0, count: tgtOklab.count)
        var tgtZoneWeightsM = [Double](repeating: 0, count: tgtOklab.count)
        var tgtZoneWeightsH = [Double](repeating: 0, count: tgtOklab.count)
        for i in tgtOklab.indices {
            let baseW = tgtWeights[i]
            guard baseW > 0, isValidStatsPixel(rgb: targetPostSamples[i].rgb, lab: tgtOklab[i]) else { continue }
            totalValidTgtW += baseW
            let mappedL = curveSpline.evaluate(tgtOklab[i].x)
            let (wS, wM, wH) = ShotMatchSplitToneZones.zoneWeights(lightness: mappedL)
            tgtZoneWeightsS[i] = baseW * wS
            tgtZoneWeightsM[i] = baseW * wM
            tgtZoneWeightsH[i] = baseW * wH
        }

        var totalValidRefW = 0.0
        var refZoneWeightsS = [Double](repeating: 0, count: refOklab.count)
        var refZoneWeightsM = [Double](repeating: 0, count: refOklab.count)
        var refZoneWeightsH = [Double](repeating: 0, count: refOklab.count)
        for i in refOklab.indices {
            let baseW = refWeights[i]
            guard baseW > 0, isValidStatsPixel(rgb: referenceSamples[i].rgb, lab: refOklab[i]) else { continue }
            totalValidRefW += baseW
            let (wS, wM, wH) = ShotMatchSplitToneZones.zoneWeights(lightness: refOklab[i].x)
            refZoneWeightsS[i] = baseW * wS
            refZoneWeightsM[i] = baseW * wM
            refZoneWeightsH[i] = baseW * wH
        }

        func zoneMoments(_ labs: [SIMD3<Double>], weights: [Double]) -> ZoneMomentsSummary {
            var sumA = 0.0
            var sumB = 0.0
            var sumW = 0.0
            var sumW2 = 0.0
            for i in labs.indices {
                let w = weights[i]
                guard w > 1e-9 else { continue }
                let lab = labs[i]
                sumA += lab.y * w
                sumB += lab.z * w
                sumW += w
                sumW2 += w * w
            }
            guard sumW > 1e-9 else {
                return ZoneMomentsSummary(
                    mean: .zero,
                    covariance: ShotMatchMatrix2x2(symmetric: 0, b: 0, c: 0),
                    totalWeight: 0,
                    effectiveCount: 0
                )
            }
            let muA = sumA / sumW
            let muB = sumB / sumW
            var c00 = 0.0
            var c01 = 0.0
            var c11 = 0.0
            for i in labs.indices {
                let w = weights[i]
                guard w > 1e-9 else { continue }
                let da = labs[i].y - muA
                let db = labs[i].z - muB
                c00 += w * da * da
                c01 += w * da * db
                c11 += w * db * db
            }
            let nEff = (sumW * sumW) / max(sumW2, 1e-18)
            return ZoneMomentsSummary(
                mean: SIMD2(muA, muB),
                covariance: ShotMatchMatrix2x2(symmetric: c00 / sumW, b: c01 / sumW, c: c11 / sumW),
                totalWeight: sumW,
                effectiveCount: nEff
            )
        }

        func blendMatrix(_ a: ShotMatchMatrix2x2, _ b: ShotMatchMatrix2x2, t: Double) -> ShotMatchMatrix2x2 {
            let keep = 1.0 - t
            return ShotMatchMatrix2x2(
                symmetric: keep * a.m00 + t * b.m00,
                b: keep * a.m01 + t * b.m01,
                c: keep * a.m11 + t * b.m11
            )
        }

        func solveZone(tgtZoneW: [Double], refZoneW: [Double]) -> ShotMatchSplitToneZones.Zone {
            guard totalValidTgtW > 1e-9, totalValidRefW > 1e-9 else {
                return ShotMatchSplitToneZones.Zone(
                    mklMatrix: globalMKL.rowMajor,
                    meanSrcAB: [globalMeanSrc.x, globalMeanSrc.y],
                    meanRefAB: [globalMeanRef.x, globalMeanRef.y]
                )
            }
            let src = zoneMoments(tgtOklab, weights: tgtZoneW)
            let ref = zoneMoments(refOklab, weights: refZoneW)
            let fracTgt = src.totalWeight / totalValidTgtW
            let fracRef = ref.totalWeight / totalValidRefW
            let conf = smoothstep(0.01, 0.06, min(fracTgt, fracRef))
                * smoothstep(4.0, 24.0, min(src.effectiveCount, ref.effectiveCount))
            if conf <= 1e-9 {
                return ShotMatchSplitToneZones.Zone(
                    mklMatrix: globalMKL.rowMajor,
                    meanSrcAB: [globalMeanSrc.x, globalMeanSrc.y],
                    meanRefAB: [globalMeanRef.x, globalMeanRef.y]
                )
            }
            let covSrcEff = blendMatrix(globalCovSrc, src.covariance, t: conf)
            let covRefEff = blendMatrix(globalCovRef, ref.covariance, t: conf)
            let meanSrcEff = globalMeanSrc + (src.mean - globalMeanSrc) * conf
            let meanRefEff = globalMeanRef + (ref.mean - globalMeanRef) * conf
            let mklZone = ShotMatchMKL.solve(
                sourceCovariance: covSrcEff,
                referenceCovariance: covRefEff,
                eigenvalueRange: ShotMatchParameters.mklEigenvalueRange
            )
            return ShotMatchSplitToneZones.Zone(
                mklMatrix: mklZone.rowMajor,
                meanSrcAB: [meanSrcEff.x, meanSrcEff.y],
                meanRefAB: [meanRefEff.x, meanRefEff.y]
            )
        }

        return ShotMatchSplitToneZones(
            shadows: solveZone(tgtZoneW: tgtZoneWeightsS, refZoneW: refZoneWeightsS),
            midtones: solveZone(tgtZoneW: tgtZoneWeightsM, refZoneW: refZoneWeightsM),
            highlights: solveZone(tgtZoneW: tgtZoneWeightsH, refZoneW: refZoneWeightsH)
        )
    }

    private static func gradeForSceneDevelopment(
        _ sourceGrade: Grade,
        pictureOwner: UUID?
    ) -> (grade: Grade, auto: AutoAdjustment?) {
        var grade = sourceGrade
        grade.shotMatch = nil
        var auto: AutoAdjustment?
        if grade.autoMode != .off, let adjustment = grade.autoAdjustment,
           grade.autoMode == .folderDefault || grade.autoMode == adjustment.mode {
            auto = adjustment
            if adjustment.mode != .off, let bias = grade.autoBias {
                grade.picture = bias.applying(to: grade.picture)
            }
        }
        if let pictureOwner, let delta = grade.shotGrades.pictureDelta(for: pictureOwner) {
            grade.picture = delta.applying(to: grade.picture)
        }
        return (grade, auto)
    }

    // MARK: - Internal Math Helpers

    static func trimmedLog2Luminance(
        _ samples: [ShotMatchSample],
        minLuminance: Double = 0.005,
        maxLuminance: Double = 0.92
    ) -> Double {
        var logs: [Double] = []
        logs.reserveCapacity(samples.count)
        for s in samples {
            let y = 0.2126 * Double(s.rgb.x) + 0.7152 * Double(s.rgb.y) + 0.0722 * Double(s.rgb.z)
            if y >= minLuminance && y <= maxLuminance {
                logs.append(log2(y))
            }
        }
        if logs.count < 16 {
            logs.removeAll(keepingCapacity: true)
            for s in samples {
                let y = 0.2126 * Double(s.rgb.x) + 0.7152 * Double(s.rgb.y) + 0.0722 * Double(s.rgb.z)
                if y > 1e-4 && y.isFinite {
                    logs.append(log2(y))
                }
            }
        }
        guard !logs.isEmpty else { return 0 }
        logs.sort()
        let lo = Int((Double(logs.count - 1) * 0.05).rounded(.down))
        let hi = max(lo, Int((Double(logs.count - 1) * 0.95).rounded(.up)))
        var sum = 0.0
        for i in lo...hi { sum += logs[i] }
        return sum / Double(hi - lo + 1)
    }

    private struct ChromaticitySummary {
        let neutralMeanRGB: SIMD3<Double>
        let neutralFraction: Double
        let fallbackMeanRGB: SIMD3<Double>
        let fallbackWeight: Double
    }

    private static func chromaticitySummary(
        _ samples: [ShotMatchSample],
        maxLuminance: Double = 0.95,
        maxChannel: Double = 1.25,
        excludeVisionSkin: Bool = false
    ) -> ChromaticitySummary {
        var neutralSum = SIMD3<Double>.zero
        var neutralWeight = 0.0
        var fallbackSum = SIMD3<Double>.zero
        var fallbackWeight = 0.0
        var validCount = 0

        for s in samples {
            let rgb = SIMD3<Double>(Double(s.rgb.x), Double(s.rgb.y), Double(s.rgb.z))
            let y = ShotMatchOklab.luma(rgb)
            guard y >= 0.005, y <= maxLuminance, rgb.max() <= maxChannel else { continue }
            validCount += 1
            let lab = ShotMatchOklab.linearToOklab(rgb)
            let chroma = hypot(lab.y, lab.z)
            let relativeChroma = chroma / max(lab.x, 0.05)
            var wNeutral = 1.0 - smoothstep(0.030, 0.080, relativeChroma)
            if excludeVisionSkin {
                wNeutral *= max(0.0, 1.0 - Double(s.skinWeight))
            }
            if wNeutral > 0 {
                neutralSum += rgb * wNeutral
                neutralWeight += wNeutral
            }
            let wFallback = 1.0 / (1.0 + 10.0 * relativeChroma)
            fallbackSum += rgb * wFallback
            fallbackWeight += wFallback
        }

        let denom = Double(max(1, validCount))
        return ChromaticitySummary(
            neutralMeanRGB: neutralWeight > 1e-6 ? neutralSum / neutralWeight : .zero,
            neutralFraction: neutralWeight / denom,
            fallbackMeanRGB: fallbackWeight > 1e-6 ? fallbackSum / fallbackWeight : .zero,
            fallbackWeight: fallbackWeight
        )
    }

    private static func solveStepBWhiteBalance(
        target: ChromaticitySummary,
        reference: ChromaticitySummary,
        allowFallback: Bool = true
    ) -> (warmth: Double, tint: Double) {
        let hasNeutral = target.neutralFraction >= 0.01 && reference.neutralFraction >= 0.01
        if hasNeutral {
            return ShotMatchOklab.solveWhiteBalance(
                sourceRGB: target.neutralMeanRGB,
                referenceRGB: reference.neutralMeanRGB
            )
        }
        guard allowFallback else { return (0, 0) }
        if target.fallbackWeight > 1e-6 && reference.fallbackWeight > 1e-6 {
            return ShotMatchOklab.solveWhiteBalance(
                sourceRGB: target.fallbackMeanRGB,
                referenceRGB: reference.fallbackMeanRGB
            )
        }
        return (0, 0)
    }

    /// Excludes crushed blacks (`Y <= 0.005`), clipped channels (`max(R, G, B) >= 0.995`), and HDR speculars (`L > 1.0`).
    static func isValidStatsPixel(rgb: SIMD3<Float>, lab: SIMD3<Double>) -> Bool {
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite,
              lab.x.isFinite, lab.y.isFinite, lab.z.isFinite else {
            return false
        }
        let y = 0.2126 * Double(rgb.x) + 0.7152 * Double(rgb.y) + 0.0722 * Double(rgb.z)
        let maxChannel = Double(rgb.max())
        return y > 0.005 && maxChannel < 0.995 && lab.x >= 0.0 && lab.x <= 1.0
    }

    static func diffuseLightnessQuantiles(
        _ labs: [SIMD3<Double>],
        samples: [ShotMatchSample]? = nil
    ) -> [Double] {
        var diffuse: [Double] = []
        diffuse.reserveCapacity(labs.count)
        if let samples, samples.count == labs.count {
            for i in labs.indices where isValidStatsPixel(rgb: samples[i].rgb, lab: labs[i]) {
                diffuse.append(labs[i].x)
            }
        } else {
            for lab in labs where lab.x.isFinite && lab.x > 0 && lab.x <= 1.0 {
                diffuse.append(lab.x)
            }
        }
        if diffuse.count < 16 {
            diffuse = labs.compactMap { lab in
                lab.x.isFinite ? min(1, max(0, lab.x)) : nil
            }
        }
        guard !diffuse.isEmpty else { return ShotMatchPCHIP.standardQuantiles }
        diffuse.sort()
        return ShotMatchPCHIP.standardQuantiles.map { p in
            let pos = Double(diffuse.count - 1) * p
            let lo = Int(floor(pos))
            let hi = min(diffuse.count - 1, lo + 1)
            let frac = pos - Double(lo)
            return diffuse[lo] + (diffuse[hi] - diffuse[lo]) * frac
        }
    }

    private static func weightedMeanLab(_ labs: [SIMD3<Double>], weights: [Double]) -> SIMD3<Double> {
        var sum = SIMD3<Double>.zero
        var total = 0.0
        for (lab, w) in zip(labs, weights) where w > 0 && lab.x.isFinite && lab.y.isFinite && lab.z.isFinite {
            sum += lab * w
            total += w
        }
        guard total > 1e-9 else {
            return SIMD3(
                ShotMatchParameters.defaultSkinCenterLab[0],
                ShotMatchParameters.defaultSkinCenterLab[1],
                ShotMatchParameters.defaultSkinCenterLab[2]
            )
        }
        return sum / total
    }

    static func weightedChromaMoments(
        _ labs: [SIMD3<Double>],
        weights: [Double],
        samples: [ShotMatchSample]? = nil
    ) -> (mean: SIMD2<Double>, covariance: ShotMatchMatrix2x2) {
        let count = min(labs.count, weights.count)
        var activeIndices: [Int] = []
        activeIndices.reserveCapacity(count)
        if let samples, samples.count >= count {
            for i in 0..<count {
                if weights[i] > 0 && isValidStatsPixel(rgb: samples[i].rgb, lab: labs[i]) {
                    activeIndices.append(i)
                }
            }
        } else {
            for i in 0..<count {
                let lab = labs[i]
                if weights[i] > 0 && lab.x.isFinite && lab.x >= 0 && lab.x <= 1.0 && lab.y.isFinite && lab.z.isFinite {
                    activeIndices.append(i)
                }
            }
        }
        if activeIndices.count < 16 {
            activeIndices.removeAll(keepingCapacity: true)
            for i in 0..<count {
                let lab = labs[i]
                if weights[i] > 0 && lab.x.isFinite && lab.y.isFinite && lab.z.isFinite {
                    activeIndices.append(i)
                }
            }
        }

        var sumA = 0.0
        var sumB = 0.0
        var totalW = 0.0
        for i in activeIndices {
            let lab = labs[i]
            let w = weights[i]
            sumA += lab.y * w
            sumB += lab.z * w
            totalW += w
        }
        guard totalW > 1e-9 else {
            return (.zero, ShotMatchMatrix2x2(symmetric: 0, b: 0, c: 0))
        }
        let muA = sumA / totalW
        let muB = sumB / totalW
        var c00 = 0.0
        var c01 = 0.0
        var c11 = 0.0
        for i in activeIndices {
            let lab = labs[i]
            let w = weights[i]
            let da = lab.y - muA
            let db = lab.z - muB
            c00 += w * da * da
            c01 += w * da * db
            c11 += w * db * db
        }
        return (
            SIMD2(muA, muB),
            ShotMatchMatrix2x2(symmetric: c00 / totalW, b: c01 / totalW, c: c11 / totalW)
        )
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}

// MARK: - GradeEngine Sampling & Cache Hashing Helpers

extension Grade {
    /// True when any enabled style layer contributes scene-light highlight bloom on a `rendersScene` grade.
    var hasActiveSceneBloom: Bool {
        guard rendersScene else { return false }
        return styleLayers.contains { layer in
            guard layer.enabled, layer.texture?.blooms == true,
                  PictureAdjustments.clamp(layer.strength, to: 0...1) > 0,
                  !(layer.mask == .brush && layer.strokes.isEmpty) else {
                return false
            }
            return true
        }
    }
}

public extension GradeEngine {
    /// Renders pre-curve scene light for Stage 1 of the `rendersScene` Shot Match split, paired with a
    /// tone-mapped guide frame for Vision face detection. Both frames share the exact crop and geometry.
    func renderForShotMatchTargetSceneLight(
        _ sourceImage: CIImage,
        with sourceGrade: Grade,
        at time: Double? = nil,
        pictureOwner: UUID? = nil
    ) -> (sceneLight: CIImage, visionGuide: CIImage) {
        let image = retouched(sourceImage, spots: sourceGrade.retouch,
                              operations: sourceGrade.retouchOperations, at: time)
        var grade = sourceGrade
        grade.shotMatch = nil
        var auto: AutoAdjustment?
        if grade.autoMode != .off, let adjustment = grade.autoAdjustment,
           grade.autoMode == .folderDefault || grade.autoMode == adjustment.mode {
            auto = adjustment
            if adjustment.mode != .off, let bias = grade.autoBias {
                grade.picture = bias.applying(to: grade.picture)
            }
        }
        if let pictureOwner, let delta = grade.shotGrades.pictureDelta(for: pictureOwner) {
            grade.picture = delta.applying(to: grade.picture)
        }

        // Pure post-gamut-compression + Auto scene light (before Picture, sceneLookGain, bloom, and curve).
        var preMatchGrade = grade
        preMatchGrade.picture = PictureAdjustments()
        preMatchGrade.look = nil
        preMatchGrade.styleLayers = []
        let light = sceneLight(image, with: preMatchGrade, auto: auto, shotMatch: nil)
        let guide = renderScene(image, with: grade, auto: auto, shotMatch: nil, bloom: nil)
        let lightFraming = grade.framing(in: light.extent)
        let guideFraming = grade.framing(in: guide.extent)
        return (
            cropAndFrameForShotMatch(light, with: grade, framing: lightFraming),
            cropAndFrameForShotMatch(guide, with: grade, framing: guideFraming)
        )
    }

    /// Renders the exact post-`renderScene` (and post-lens-correction) target pixels that enter the post-scene
    /// `applyShotMatch(..., postSceneOnly: true)` pass in `renderPicture`, including `sceneMatch` EV/WB gains,
    /// `sceneLookGain`, and `sceneBloom`.
    func renderForShotMatchTargetPostScene(
        _ sourceImage: CIImage,
        with sourceGrade: Grade,
        sceneMatch: ShotMatchLayer?,
        at time: Double? = nil,
        sourceScale: CGFloat = 1,
        pictureOwner: UUID? = nil,
        sourceIsHDR: Bool = false
    ) -> CIImage {
        let image = retouched(sourceImage, spots: sourceGrade.retouch,
                              operations: sourceGrade.retouchOperations, at: time)
        var grade = sourceGrade
        grade.shotMatch = nil

        var auto: AutoAdjustment?
        if grade.autoMode != .off, let adjustment = grade.autoAdjustment,
           grade.autoMode == .folderDefault || grade.autoMode == adjustment.mode {
            auto = adjustment
            if adjustment.mode != .off, let bias = grade.autoBias {
                grade.picture = bias.applying(to: grade.picture)
            }
        }
        if let pictureOwner, let delta = grade.shotGrades.pictureDelta(for: pictureOwner) {
            grade.picture = delta.applying(to: grade.picture)
        }

        let resolve: (String) -> Cube? = { key in grade.layerStyles[key] ?? StockLook(rawValue: key).map { Cube(stock: $0) } }
        let sourceCrop = grade.cropBounds(in: image.extent)
        let bloom = sceneBloom(
            image,
            with: grade,
            auto: auto,
            shotMatch: sceneMatch,
            at: time,
            referenceBounds: sourceCrop,
            resolve: resolve
        )
        var result = renderScene(image, with: grade, auto: auto, shotMatch: sceneMatch, bloom: bloom)
        let framing = grade.framing(in: result.extent)
        if grade.geometry.removeVignetting || grade.geometry.removeFringing {
            result = framing.applyLensCorrections(
                to: result,
                removeVignetting: grade.geometry.removeVignetting,
                removeFringing: grade.geometry.removeFringing,
                sourceScale: sourceScale
            )
        }
        return cropAndFrameForShotMatch(result, with: grade, framing: framing)
    }

    /// Renders a target frame up to the exact Shot Match insertion point in `renderPicture`:
    /// after retouch, normalization/Auto (or built-in scene rendering with `sceneLookGain` and `sceneBloom`)
    /// and lens corrections, framed/cropped to the visible region, and before `shotMatch`, display `adjustPicture`,
    /// creative `look`, and `styleLayers`.
    func renderForShotMatchTarget(
        _ sourceImage: CIImage,
        with sourceGrade: Grade,
        at time: Double? = nil,
        sourceScale: CGFloat = 1,
        pictureOwner: UUID? = nil,
        sourceIsHDR: Bool = false
    ) -> CIImage {
        if sourceGrade.rendersScene {
            return renderForShotMatchTargetPostScene(
                sourceImage,
                with: sourceGrade,
                sceneMatch: nil,
                at: time,
                sourceScale: sourceScale,
                pictureOwner: pictureOwner,
                sourceIsHDR: sourceIsHDR
            )
        }
        let image = retouched(sourceImage, spots: sourceGrade.retouch,
                              operations: sourceGrade.retouchOperations, at: time)
        var grade = sourceGrade
        grade.shotMatch = nil
        grade.look = nil
        grade.styleLayers = []

        var auto: AutoAdjustment?
        if grade.autoMode != .off, let adjustment = grade.autoAdjustment,
           grade.autoMode == .folderDefault || grade.autoMode == adjustment.mode {
            auto = adjustment
        }

        var result = normalize(image, with: grade)
        if let auto { result = auto.apply(to: result) }

        let framing = grade.framing(in: result.extent)
        if grade.geometry.removeVignetting || grade.geometry.removeFringing {
            result = framing.applyLensCorrections(
                to: result,
                removeVignetting: grade.geometry.removeVignetting,
                removeFringing: grade.geometry.removeFringing,
                sourceScale: sourceScale
            )
        }
        return cropAndFrameForShotMatch(result, with: grade, framing: framing)
    }

    /// Renders a reference frame for `ShotMatcher`:
    /// - `.graded`: full rendered picture (including the reference's own grade, looks, and style layers, without grain/text).
    /// - `.source`: normalized camera/display image only (no Auto, Shot Match, Picture, Look, or Style Layers), framed/cropped.
    func renderForShotMatchReference(
        _ sourceImage: CIImage,
        with sourceGrade: Grade,
        mode: ShotMatchReference.Mode,
        at time: Double? = nil,
        sourceScale: CGFloat = 1,
        pictureOwner: UUID? = nil,
        sourceIsHDR: Bool = false
    ) -> CIImage {
        switch mode {
        case .graded, .light:
            return renderPicture(
                sourceImage,
                with: mode == .light ? sourceGrade.withoutLook : sourceGrade,
                at: time,
                showFullCanvas: false,
                sourceScale: sourceScale,
                pictureOwner: pictureOwner,
                sourceIsHDR: sourceIsHDR
            ).picture
        case .source:
            let image = retouched(sourceImage, spots: sourceGrade.retouch,
                                  operations: sourceGrade.retouchOperations, at: time)
            var neutral = Grade()
            neutral.input = sourceGrade.input
            neutral.rendering = sourceGrade.rendering
            neutral.technicalLook = sourceGrade.technicalLook
            neutral.crop = sourceGrade.crop
            neutral.cropRectangle = sourceGrade.cropRectangle
            neutral.customCropRatio = sourceGrade.customCropRatio
            neutral.geometry = sourceGrade.geometry

            var result: CIImage
            if neutral.rendersScene {
                result = renderScene(image, with: neutral, auto: nil, bloom: nil)
            } else {
                result = normalize(image, with: neutral)
            }
            let framing = neutral.framing(in: result.extent)
            if neutral.geometry.removeVignetting || neutral.geometry.removeFringing {
                result = framing.applyLensCorrections(
                    to: result,
                    removeVignetting: neutral.geometry.removeVignetting,
                    removeFringing: neutral.geometry.removeFringing,
                    sourceScale: sourceScale
                )
            }
            return cropAndFrameForShotMatch(result, with: neutral, framing: framing)
        }
    }

    private func cropAndFrameForShotMatch(_ image: CIImage, with grade: Grade, framing: PictureFraming) -> CIImage {
        var result = image
        let crop = grade.cropBounds(in: result.extent)
        if !grade.geometry.isSpatialIdentity {
            result = framing.apply(to: result)
        }
        let toOrigin = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
        return result.cropped(to: crop).transformed(by: toOrigin)
    }

    /// Canonical SHA-256 hex digest of the grade fields that affect Shot Match sampling for the given role and mode.
    ///
    /// Shared by both `ShotMatcher`'s `AnalysisCacheKey` and Workspace stale detection:
    /// - Resolves `input`, `technicalLook`, and `autoMode` deterministically from `sourceURL` (omitting runtime `autoAdjustment`).
    /// - Uses deterministic `Cube.canonicalIdentity` (never random per-session `Cube.id`), safe with duplicate `styleKey` layers.
    /// - Includes normalized `timeline` and relevant `shotGrades` (single owner when `pictureOwner` is set, else all).
    /// - Includes `sceneLookGain` and blooming `styleLayers` for `rendersScene` targets.
    static func shotMatchGradeHash(
        for grade: Grade,
        sourceURL: URL? = nil,
        role: ShotMatchSampleRole,
        referenceMode: ShotMatchReference.Mode?,
        pictureOwner: UUID? = nil
    ) -> String {
        if role == .reference, referenceMode == .light {
            return shotMatchGradeHash(for: grade.withoutLook, sourceURL: sourceURL, role: role, referenceMode: .graded, pictureOwner: pictureOwner)
        }
        struct GradeHashInput: Encodable {
            let role: String
            let referenceMode: String?
            let input: InputProfile
            let rendering: LogRendering
            let technicalLookIdentity: String?
            let retouch: [RetouchSpot]
            let retouchOperations: [RetouchOperation]?
            let geometry: PictureGeometry
            let crop: String
            let cropRectangle: [Double]?
            let customCropRatio: Double?
            let timeline: TimelineEdits?
            let autoMode: AutoMode?
            let autoBias: AutoBias?
            let picture: PictureAdjustments?
            let shotMatch: ShotMatchLayer?
            let shotOverrides: [String: ShotGradeOverride]?
            let shotPictureDeltas: [String: ShotPictureDelta]?
            let lookIdentity: String?
            let strength: Double?
            let sceneLookGain: Double?
            let styleLayers: [StyleLayerDecision]?
            let layerStyleIdentities: [String: String]?
        }

        let isVideo = sourceURL.map(Self.isVideo) ?? true
        let effectiveInput = sourceURL.map { grade.input.supported(for: $0) } ?? grade.input
        let effectiveTechnicalLook = isVideo ? grade.technicalLook : nil
        let effectiveRendersScene = effectiveInput == .cameraRaw
            || (effectiveInput.isLog && effectiveTechnicalLook?.canBeTechnical != true)
        let resolvedAutoMode = sourceURL.map { grade.autoMode.resolved(for: $0, input: effectiveInput) } ?? grade.autoMode

        let rect: [Double]? = grade.cropRectangle.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        let includeAuto = role == .target || referenceMode == .graded
        let includeFullGrade = role == .reference && referenceMode == .graded
        let includeSceneTargetExtras = role == .target && effectiveRendersScene

        var normalizedTimeline = grade.timeline
        normalizedTimeline.rippleDelete = true
        let hashedTimeline: TimelineEdits? = (isVideo && normalizedTimeline.hasEdits) ? normalizedTimeline : nil

        let payloadPicture: PictureAdjustments?
        if includeFullGrade {
            payloadPicture = grade.picture
        } else if includeSceneTargetExtras {
            var sceneOnly = PictureAdjustments()
            sceneOnly.exposure = grade.picture.exposure
            sceneOnly.warmth = grade.picture.warmth
            sceneOnly.tint = grade.picture.tint
            sceneOnly.contrast = grade.picture.contrast
            sceneOnly.highlights = grade.picture.highlights
            sceneOnly.shadows = grade.picture.shadows
            payloadPicture = sceneOnly
        } else {
            payloadPicture = nil
        }

        let hashedShotOverrides: [String: ShotGradeOverride]?
        let hashedShotPictureDeltas: [String: ShotPictureDelta]?
        if includeFullGrade {
            if let pictureOwner {
                if let override = grade.shotGrades[pictureOwner], !override.isEmpty {
                    hashedShotOverrides = [pictureOwner.uuidString: override]
                } else {
                    hashedShotOverrides = nil
                }
            } else if !grade.shotGrades.isEmpty {
                var map: [String: ShotGradeOverride] = [:]
                for id in grade.shotGrades.sectionIDs {
                    if let override = grade.shotGrades[id], !override.isEmpty {
                        map[id.uuidString] = override
                    }
                }
                hashedShotOverrides = map.isEmpty ? nil : map
            } else {
                hashedShotOverrides = nil
            }
            hashedShotPictureDeltas = nil
        } else if includeSceneTargetExtras {
            hashedShotOverrides = nil
            if let pictureOwner {
                if let delta = grade.shotGrades.pictureDelta(for: pictureOwner), !delta.isEmpty {
                    hashedShotPictureDeltas = [pictureOwner.uuidString: delta]
                } else {
                    hashedShotPictureDeltas = nil
                }
            } else if grade.shotGrades.hasAnyPictureDelta {
                var map: [String: ShotPictureDelta] = [:]
                for id in grade.shotGrades.sectionIDs {
                    if let delta = grade.shotGrades.pictureDelta(for: id), !delta.isEmpty {
                        map[id.uuidString] = delta
                    }
                }
                hashedShotPictureDeltas = map.isEmpty ? nil : map
            } else {
                hashedShotPictureDeltas = nil
            }
        } else {
            hashedShotOverrides = nil
            hashedShotPictureDeltas = nil
        }

        func resolvedStyleIdentities(for layers: [StyleLayerDecision]) -> [String: String] {
            let pairs: [(String, String)] = layers.compactMap(\.styleKey).compactMap { key in
                let cube = grade.layerStyles[key] ?? StockLook(rawValue: key).map { Cube(stock: $0) }
                return cube.map { (key, $0.canonicalIdentity) }
            }
            return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        }

        let hashedStyleLayers: [StyleLayerDecision]?
        let hashedLayerStyleIdentities: [String: String]?
        if includeFullGrade {
            hashedStyleLayers = grade.styleLayers
            let identities = resolvedStyleIdentities(for: grade.styleLayers)
            hashedLayerStyleIdentities = identities.isEmpty ? nil : identities
        } else if includeSceneTargetExtras {
            let blooming = grade.styleLayers.filter { layer in
                layer.enabled && layer.texture?.blooms == true
                    && PictureAdjustments.clamp(layer.strength, to: 0...1) > 0
                    && !(layer.mask == .brush && layer.strokes.isEmpty)
            }
            hashedStyleLayers = blooming.isEmpty ? nil : blooming
            let identities = resolvedStyleIdentities(for: blooming)
            hashedLayerStyleIdentities = identities.isEmpty ? nil : identities
        } else {
            hashedStyleLayers = nil
            hashedLayerStyleIdentities = nil
        }

        let hashedSceneLookGain: Double?
        if includeSceneTargetExtras, grade.lookStrength > 0,
           let gain = grade.look?.sceneExposureGain, gain.isFinite, gain > 0 {
            hashedSceneLookGain = Double(pow(gain, Float(grade.lookStrength)))
        } else {
            hashedSceneLookGain = nil
        }

        let hashInput = GradeHashInput(
            role: role.rawValue,
            referenceMode: referenceMode?.rawValue,
            input: effectiveInput,
            rendering: grade.rendering,
            technicalLookIdentity: effectiveTechnicalLook?.canonicalIdentity,
            retouch: grade.retouch,
            retouchOperations: grade.retouchOperations.isEmpty ? nil : grade.retouchOperations,
            geometry: grade.geometry.normalized,
            crop: grade.crop.rawValue,
            cropRectangle: rect,
            customCropRatio: grade.customCropRatio,
            timeline: hashedTimeline,
            autoMode: includeAuto ? resolvedAutoMode : nil,
            autoBias: (includeAuto && resolvedAutoMode != .off) ? grade.autoBias : nil,
            picture: payloadPicture,
            shotMatch: includeFullGrade ? (pictureOwner != nil ? grade.effectiveShotMatch(for: pictureOwner) : grade.shotMatch) : nil,
            shotOverrides: hashedShotOverrides,
            shotPictureDeltas: hashedShotPictureDeltas,
            lookIdentity: includeFullGrade ? grade.look?.canonicalIdentity : nil,
            strength: includeFullGrade ? grade.lookStrength : nil,
            sceneLookGain: hashedSceneLookGain,
            styleLayers: hashedStyleLayers,
            layerStyleIdentities: hashedLayerStyleIdentities
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(hashInput)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Reference & Mismatch Diagnostics (UX-213, UX-280)

/// Pure warning predicates for Shot Match reference frames and shared creative Styles (`UX-213`, `UX-280`).
public enum ShotMatchReferenceWarning: Equatable, Sendable {
    case nearBlack
    case veryDark
    case clipped
    case flat

    public var pickerMessage: String {
        switch self {
        case .nearBlack:
            "This frame is nearly black — scrub to a representative frame or Import Still Reference…"
        case .veryDark:
            "This frame is very dark, so the match may be weak. Scrub to a representative frame or Import Still Reference…"
        case .clipped:
            "This frame is heavily clipped — scrub to a representative frame for a cleaner match."
        case .flat:
            "This frame has almost no tone range — scrub to a representative frame."
        }
    }
}

/// Shared App↔CLI diagnostics for Shot Match reference frame quality, shared creative Styles, and HDR/SDR mismatch.
public enum ShotMatchReferenceDiagnostics: Sendable {
    /// Evaluates sRGB luminance statistics of a candidate reference `CIImage` on a 32×18 sample grid to flag
    /// unusable frames before commit (`UX-213`, `UX-280`).
    public static func frameWarning(
        for image: CIImage,
        context: CIContext = SharedCIContexts.sRGBNoCache
    ) -> ShotMatchReferenceWarning? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite,
              extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0 else {
            return nil
        }
        let w = 32
        let h = 18
        let translated = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaled = translated.transformed(
            by: CGAffineTransform(scaleX: CGFloat(w) / extent.width, y: CGFloat(h) / extent.height)
        )
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        context.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: w * 4,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )

        let count = Double(w * h)
        var sum = 0.0
        var sumSq = 0.0
        var clippedPixels = 0
        for i in 0..<(w * h) {
            let offset = i * 4
            let r = Double(pixels[offset]) / 255.0
            let g = Double(pixels[offset + 1]) / 255.0
            let b = Double(pixels[offset + 2]) / 255.0
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sum += luma
            sumSq += luma * luma
            if luma > 0.96 { clippedPixels += 1 }
        }
        let mean = sum / count
        let variance = max(0, sumSq / count - mean * mean)
        let stdDev = sqrt(variance)
        if mean < 0.035 { return .nearBlack }
        if mean < 0.08 { return .veryDark }
        if mean > 0.94 || Double(clippedPixels) / count > 0.75 { return .clipped }
        if stdDev < 0.015 { return .flat }
        return nil
    }

    /// Evaluates a `CGImage` candidate reference through the canonical sRGB `CIImage` path so App and CLI
    /// compute identical luminance and standard deviation statistics.
    public static func frameWarning(
        for image: CGImage,
        context: CIContext = SharedCIContexts.sRGBNoCache
    ) -> ShotMatchReferenceWarning? {
        frameWarning(for: CIImage(cgImage: image), context: context)
    }

    /// Returns the display name of a creative style shared between target and reference grades when matching
    /// in `.graded` mode (`UX-213`, `UX-280`), using deterministic sorted key order so App and CLI agree.
    public static func sharedCreativeStyleName(
        targetGrade: Grade,
        referenceGrade: Grade,
        referenceMode: ShotMatchReference.Mode
    ) -> String? {
        guard referenceMode == .graded else { return nil }
        let target = activeCreativeStyles(in: targetGrade)
        let reference = activeCreativeStyles(in: referenceGrade)
        for key in target.names.keys.sorted() where reference.names[key] != nil || reference.layerTitles[key] != nil {
            return target.names[key]
        }
        for key in target.layerTitles.keys.sorted() where reference.names[key] != nil {
            return target.layerTitles[key]
        }
        return nil
    }

    /// Returns a dynamic-range mismatch warning when reference and target differ between HDR and SDR.
    public static func hdrMismatchWarning(
        referenceIsHDR: Bool,
        targetIsHDR: Bool
    ) -> String? {
        guard referenceIsHDR != targetIsHDR else { return nil }
        return "Reference and target have mismatched dynamic ranges (HDR vs SDR) — highlights and tone mapping may differ."
    }

    /// Resolves the effective reference grade used when rendering a reference frame for diagnostic inspection.
    public static func diagnosticReferenceGrade(
        from sourceGrade: Grade,
        mode: ShotMatchReference.Mode
    ) -> Grade {
        switch mode {
        case .graded:
            return sourceGrade
        case .light:
            return sourceGrade.withoutLook
        case .source:
            var neutral = Grade()
            neutral.input = sourceGrade.input
            neutral.rendering = sourceGrade.rendering
            neutral.technicalLook = sourceGrade.technicalLook
            neutral.crop = sourceGrade.crop
            neutral.cropRectangle = sourceGrade.cropRectangle
            neutral.customCropRatio = sourceGrade.customCropRatio
            neutral.geometry = sourceGrade.geometry
            neutral.retouch = sourceGrade.retouch
            neutral.retouchOperations = sourceGrade.retouchOperations
            neutral.timeline = sourceGrade.timeline
            return neutral
        }
    }

    /// The active styles by key. An imported style used as the base look has only its title to go by, so `layerTitles`
    /// also gives the imported styles used as layers by title, to compare with a base look.
    private static func activeCreativeStyles(in grade: Grade) -> (names: [String: String], layerTitles: [String: String]) {
        func titleKey(_ style: Cube) -> String { "title:" + style.title.lowercased() }
        var names: [String: String] = [:], layerTitles: [String: String] = [:]
        if let look = grade.look, grade.strength > 0 {
            names[look.stockLook?.rawValue ?? titleKey(look)] = look.title
        }
        for layer in grade.styleLayers where layer.enabled && layer.strength > 0 {
            guard let key = layer.styleKey else { continue }
            names[key] = layer.name
            if let style = grade.layerStyles[key], style.stockLook == nil { layerTitles[titleKey(style)] = layer.name }
        }
        return (names, layerTitles)
    }
}
