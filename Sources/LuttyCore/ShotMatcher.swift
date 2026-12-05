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

/// Off-main solver computing an editable `ShotMatchLayer` from proxy frames in linear Rec.709 and Oklab.
public actor ShotMatcher {
    public static let cacheFeatureID = "shots.match-stats"
    public static let cacheModelID = "oklab-mkl-vision"
    public static let cacheModelVersion = "1"
    public static let cacheSchemaVersion = 1
    public static let statsRevision = 1
    public static let maxProxyLongEdge: CGFloat = 384
    static let maxStoredSamples = 4_096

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

    /// Matches a target photo/video/shot to a reference photo/video frame, using `AnalysisCache` when configured.
    public func match(
        target: ShotMatchInput,
        reference: ShotMatchInput,
        referenceMode: ShotMatchReference.Mode = .graded,
        options: ShotMatchOptions = ShotMatchOptions()
    ) async throws -> ShotMatchLayer {
        try await matchWithResult(
            target: target,
            reference: reference,
            referenceMode: referenceMode,
            options: options
        ).layer
    }

    /// Matches a target photo/video/shot to a reference photo/video frame and returns diagnostics alongside the layer.
    public func matchWithResult(
        target: ShotMatchInput,
        reference: ShotMatchInput,
        referenceMode: ShotMatchReference.Mode = .graded,
        options: ShotMatchOptions = ShotMatchOptions()
    ) async throws -> ShotMatchResult {
        let started = ContinuousClock.now
        try Task.checkCancellation()

        let (refStats, refHit, refGradeHash) = try await extractStats(
            for: reference,
            role: .reference,
            referenceMode: referenceMode
        )
        try Task.checkCancellation()

        let (tgtStats, tgtHit, _) = try await extractStats(
            for: target,
            role: .target,
            referenceMode: nil
        )
        try Task.checkCancellation()

        let parameters = Self.solve(
            targetSamples: tgtStats.samples,
            referenceSamples: refStats.samples,
            targetFacesDetected: tgtStats.facesDetected,
            referenceFacesDetected: refStats.facesDetected,
            options: options
        )
        let refMetadata = ShotMatchReference(
            path: reference.url.standardizedFileURL.path,
            frameTime: reference.frameTime,
            referenceMode: referenceMode,
            sourceSummary: reference.url.lastPathComponent,
            facesDetected: refStats.facesDetected,
            referenceGradeHash: referenceMode == .graded ? refGradeHash : nil
        )
        let layer = ShotMatchLayer(reference: refMetadata, parameters: parameters, options: options)
        let elapsed = started.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        return ShotMatchResult(
            layer: layer,
            targetFacesDetected: tgtStats.facesDetected,
            referenceFacesDetected: refStats.facesDetected,
            targetCacheHit: tgtHit,
            referenceCacheHit: refHit,
            elapsedMilliseconds: elapsedMs
        )
    }

    // MARK: - Public API (In-Memory CIImage)

    /// Matches two in-memory `CIImage` frames directly (useful for live viewer frames and unit tests).
    public func match(
        targetImage: CIImage,
        targetGrade: Grade = Grade(),
        targetPictureOwner: UUID? = nil,
        referenceImage: CIImage,
        referenceGrade: Grade = Grade(),
        referencePictureOwner: UUID? = nil,
        reference: ShotMatchReference = ShotMatchReference(),
        options: ShotMatchOptions = ShotMatchOptions(),
        allowVision: Bool = true
    ) async throws -> ShotMatchLayer {
        try Task.checkCancellation()
        let renderedTarget = engine.renderForShotMatchTarget(
            targetImage,
            with: targetGrade,
            pictureOwner: targetPictureOwner
        )
        let renderedReference = engine.renderForShotMatchReference(
            referenceImage,
            with: referenceGrade,
            mode: reference.referenceMode,
            pictureOwner: referencePictureOwner
        )
        try Task.checkCancellation()

        let tgtStats = extractProxyStats(from: [renderedTarget], allowVision: allowVision)
        let refStats = extractProxyStats(from: [renderedReference], allowVision: allowVision)
        let parameters = Self.solve(
            targetSamples: tgtStats.samples,
            referenceSamples: refStats.samples,
            targetFacesDetected: tgtStats.facesDetected,
            referenceFacesDetected: refStats.facesDetected,
            options: options
        )
        var resolvedReference = reference
        resolvedReference.facesDetected = refStats.facesDetected
        if resolvedReference.referenceMode == .graded && resolvedReference.referenceGradeHash == nil {
            resolvedReference.referenceGradeHash = GradeEngine.shotMatchGradeHash(
                for: referenceGrade,
                role: .reference,
                referenceMode: .graded,
                pictureOwner: referencePictureOwner
            )
        }
        return ShotMatchLayer(reference: resolvedReference, parameters: parameters, options: options)
    }

    // MARK: - URL Extraction & AnalysisCache Wiring

    private struct CacheKeyParameters: Encodable {
        let sampleRole: String
        let referenceMode: String?
        let frameTimeMs: Int64?
        let spanStartMs: Int64?
        let spanEndMs: Int64?
        let maxFrames: Int
        let gradeHash: String
        let statsRevision: Int
    }

    private func extractStats(
        for input: ShotMatchInput,
        role: ShotMatchSampleRole,
        referenceMode: ShotMatchReference.Mode?
    ) async throws -> (stats: ShotMatchFrameStats, cacheHit: Bool, gradeHash: String) {
        guard input.url.isFileURL else {
            throw LuttyError.message("Shot Match source URL must be a local file URL.")
        }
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

        // Resolve span (for multi-frame video sampling) before building cache key so key captures PTS / span.
        var spanStart: Double?
        var spanEnd: Double?
        var sampleTimes: [Double] = []
        let maxFrames: Int
        if isVideo {
            if let explicitTime = input.frameTime, explicitTime.isFinite {
                let clamped = max(0, explicitTime)
                sampleTimes = [clamped]
                maxFrames = 1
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
            }
        } else {
            maxFrames = 1
        }

        let effectiveOwner: UUID? = input.shotSectionID
        let gradeHash = GradeEngine.shotMatchGradeHash(
            for: prepared,
            role: role,
            referenceMode: referenceMode,
            pictureOwner: effectiveOwner
        )

        let sourceFingerprint = SourceFingerprint(standardized)
        let cacheKey: AnalysisCacheKey?
        if let sourceFingerprint {
            let params = CacheKeyParameters(
                sampleRole: role.rawValue,
                referenceMode: referenceMode?.rawValue,
                frameTimeMs: input.frameTime.map { Int64((max(0, $0) * 1000.0).rounded()) },
                spanStartMs: spanStart.map { Int64(($0 * 1000.0).rounded()) },
                spanEndMs: spanEnd.map { Int64(($0 * 1000.0).rounded()) },
                maxFrames: maxFrames,
                gradeHash: gradeHash,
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
        if let cache, let key = cacheKey {
            try Task.checkCancellation()
            snapshot = try? cache.get([key])
            if let data = snapshot?.hits[key],
               SourceFingerprint(standardized) == sourceFingerprint,
               let cached = try? JSONDecoder().decode(ShotMatchFrameStats.self, from: data),
               cached.statsRevision == Self.statsRevision,
               !cached.samples.isEmpty {
                return (cached, true, gradeHash)
            }
        }

        try Task.checkCancellation()
        var renderedFrames: [CIImage] = []
        if !isVideo {
            let still = try engine.openStill(
                standardized,
                preview: true,
                lensCorrection: prepared.geometry.rawLensCorrection,
                input: prepared.input
            )
            let rendered = renderSampleImage(
                still,
                with: prepared,
                role: role,
                referenceMode: referenceMode,
                time: nil,
                pictureOwner: effectiveOwner
            )
            renderedFrames.append(rendered)
        } else {
            var seenTimes: Set<Int64> = []
            var lastError: Error?
            for t in sampleTimes {
                try Task.checkCancellation()
                do {
                    let frame = try await engine.editedVideoFrameWithOwner(from: standardized, at: t, with: prepared)
                    if frame.isGap { continue }
                    let quantized = Int64((frame.time * 1000.0).rounded())
                    guard seenTimes.insert(quantized).inserted else { continue }
                    let owner = effectiveOwner ?? frame.pictureOwner
                    let rendered = renderSampleImage(
                        frame.image,
                        with: prepared,
                        role: role,
                        referenceMode: referenceMode,
                        time: frame.time,
                        pictureOwner: owner
                    )
                    renderedFrames.append(rendered)
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
            if renderedFrames.isEmpty {
                do {
                    let fallback = try await engine.editedVideoFrameWithOwner(from: standardized, at: 0, with: prepared)
                    let owner = effectiveOwner ?? fallback.pictureOwner
                    renderedFrames.append(renderSampleImage(
                        fallback.image,
                        with: prepared,
                        role: role,
                        referenceMode: referenceMode,
                        time: fallback.time,
                        pictureOwner: owner
                    ))
                } catch {
                    try Task.checkCancellation()
                    throw lastError ?? error
                }
            }
        }

        let stats = extractProxyStats(from: renderedFrames, allowVision: true)
        if let cache, let key = cacheKey,
           SourceFingerprint(standardized) == sourceFingerprint,
           let encoded = try? JSONEncoder().encode(stats) {
            try? cache.put(encoded, for: key, generation: snapshot?.generation)
        }
        return (stats, false, gradeHash)
    }

    private func renderSampleImage(
        _ image: CIImage,
        with grade: Grade,
        role: ShotMatchSampleRole,
        referenceMode: ShotMatchReference.Mode?,
        time: Double?,
        pictureOwner: UUID?
    ) -> CIImage {
        switch role {
        case .target:
            return engine.renderForShotMatchTarget(image, with: grade, at: time, pictureOwner: pictureOwner)
        case .reference:
            return engine.renderForShotMatchReference(
                image,
                with: grade,
                mode: referenceMode ?? .graded,
                at: time,
                pictureOwner: pictureOwner
            )
        }
    }

    private func resolveVideoSamplePlan(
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

    private func extractProxyStats(from images: [CIImage], allowVision: Bool) -> ShotMatchFrameStats {
        guard !images.isEmpty else {
            return ShotMatchFrameStats(frameCount: 0, facesDetected: 0, usedVisionFaces: false, samples: [])
        }
        let perFrameBudget = max(1, Self.maxStoredSamples / images.count)
        var pooled: [ShotMatchSample] = []
        pooled.reserveCapacity(min(Self.maxStoredSamples, perFrameBudget * images.count))
        var maxFaces = 0
        var usedVision = false

        for image in images {
            let extent = image.extent
            let longEdge = max(extent.width, extent.height)
            guard !extent.isInfinite, extent.width >= 1, extent.height >= 1, longEdge.isFinite else { continue }
            let scale = min(1, Self.maxProxyLongEdge / longEdge)
            let width = max(1, Int((extent.width * scale).rounded()))
            let height = max(1, Int((extent.height * scale).rounded()))
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)

            var proxy = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            if scale < 1 {
                proxy = proxy.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                    "inputScale": Double(height) / extent.height,
                    "inputAspectRatio": (Double(width) / extent.width) / (Double(height) / extent.height),
                ]).cropped(to: bounds)
            } else {
                proxy = proxy.cropped(to: bounds)
            }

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

            let pixelCount = width * height
            var linearPixels = [SIMD3<Float>](repeating: .zero, count: pixelCount)
            var validMask = [Bool](repeating: false, count: pixelCount)
            for i in 0..<pixelCount {
                let base = i * 4
                let alpha = rgba[base + 3]
                guard alpha > 0.01 else { continue }
                let enc = SIMD3<Float>(rgba[base] / alpha, rgba[base + 1] / alpha, rgba[base + 2] / alpha)
                let lin = ColourReference.linear(enc)
                if lin.x.isFinite, lin.y.isFinite, lin.z.isFinite {
                    linearPixels[i] = lin
                    validMask[i] = true
                }
            }

            let cgImage: CGImage? = allowVision && min(width, height) >= VisionSkinMasker.minimumVisionDimension
                ? engine.context.createCGImage(proxy, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
                : nil
            let skinMask = VisionSkinMasker.buildMask(
                cgImage: cgImage,
                linearPixels: linearPixels,
                width: width,
                height: height,
                allowVision: allowVision
            )
            maxFaces = max(maxFaces, skinMask.facesDetected)
            usedVision = usedVision || skinMask.usedVisionFaces

            // Deterministically stride-subsample valid pixels to fit the frame budget.
            var validIndices: [Int] = []
            validIndices.reserveCapacity(pixelCount)
            for i in 0..<pixelCount where validMask[i] { validIndices.append(i) }
            guard !validIndices.isEmpty else { continue }

            if validIndices.count <= perFrameBudget {
                for idx in validIndices {
                    pooled.append(ShotMatchSample(rgb: linearPixels[idx], skinWeight: skinMask.weights[idx]))
                }
            } else {
                let step = Double(validIndices.count) / Double(perFrameBudget)
                for k in 0..<perFrameBudget {
                    let pos = min(validIndices.count - 1, Int((Double(k) + 0.5) * step))
                    let idx = validIndices[pos]
                    pooled.append(ShotMatchSample(rgb: linearPixels[idx], skinWeight: skinMask.weights[idx]))
                }
            }
        }

        return ShotMatchFrameStats(
            frameCount: images.count,
            facesDetected: maxFaces,
            usedVisionFaces: usedVision,
            samples: pooled
        )
    }

    // MARK: - Pure-Math Core Solver (internal, testable without images)

    /// Solves Exposure EV -> Bradford WB (`warmth`, `tint`) -> 7-knot PCHIP L curve -> regularized 2x2 Oklab MKL
    /// with optional skin weighting.
    static func solve(
        targetSamples: [ShotMatchSample],
        referenceSamples: [ShotMatchSample],
        targetFacesDetected: Int = 0,
        referenceFacesDetected: Int = 0,
        options: ShotMatchOptions = ShotMatchOptions()
    ) -> ShotMatchParameters {
        guard !targetSamples.isEmpty, !referenceSamples.isEmpty else {
            return .identity
        }

        // Step A: Exposure EV (5%–95% trimmed log2 luminance excluding deep shadows < 0.005 and highlights > 0.92).
        let logYTgt = trimmedLog2Luminance(targetSamples)
        let logYRef = trimmedLog2Luminance(referenceSamples)
        let rawEV = (logYRef.isFinite && logYTgt.isFinite) ? (logYRef - logYTgt) : 0
        let exposureEV = min(ShotMatchParameters.exposureRange.upperBound,
                             max(ShotMatchParameters.exposureRange.lowerBound, rawEV))
        let evGain = Float(exp2(exposureEV))

        // Apply solved exposure to target samples ahead of Step B.
        var postEVTarget: [ShotMatchSample] = []
        postEVTarget.reserveCapacity(targetSamples.count)
        for s in targetSamples {
            postEVTarget.append(ShotMatchSample(rgb: s.rgb * evGain, skinWeight: s.skinWeight))
        }

        // Step B: White balance (neutral-weighted + skin-anchored Bradford LMS projected onto Lutty warmth/tint).
        let tgtChromaSummary = chromaticitySummary(postEVTarget)
        let refChromaSummary = chromaticitySummary(referenceSamples)
        let tgtHasSkin = tgtChromaSummary.skinFraction >= 0.005
        let refHasSkin = refChromaSummary.skinFraction >= 0.005
        let bothHaveSkin = options.skinAware && tgtHasSkin && refHasSkin

        let (warmth, tint) = solveStepBWhiteBalance(
            target: tgtChromaSummary,
            reference: refChromaSummary,
            anchorOnSkin: bothHaveSkin
        )
        let wbGains = ShotMatchParameters.whiteBalanceGains(warmth: warmth, tint: tint)

        // Apply solved WB to target samples ahead of Steps C and D so curves and MKL match the kernel's input.
        var tgtOklab: [SIMD3<Double>] = []
        tgtOklab.reserveCapacity(postEVTarget.count)
        var tgtSkinWeights: [Double] = []
        tgtSkinWeights.reserveCapacity(postEVTarget.count)
        for s in postEVTarget {
            let rgbWB = s.rgb * wbGains
            let lab = ShotMatchOklab.linearToOklab(SIMD3<Double>(Double(rgbWB.x), Double(rgbWB.y), Double(rgbWB.z)))
            tgtOklab.append(lab)
            tgtSkinWeights.append(Double(s.skinWeight))
        }

        var refOklab: [SIMD3<Double>] = []
        refOklab.reserveCapacity(referenceSamples.count)
        var refSkinWeights: [Double] = []
        refSkinWeights.reserveCapacity(referenceSamples.count)
        for s in referenceSamples {
            let lab = ShotMatchOklab.linearToOklab(SIMD3<Double>(Double(s.rgb.x), Double(s.rgb.y), Double(s.rgb.z)))
            refOklab.append(lab)
            refSkinWeights.append(Double(s.skinWeight))
        }

        // Step C: 7-knot monotonic PCHIP tone curve on diffuse Oklab L quantiles.
        let tgtLQuantiles = diffuseLightnessQuantiles(tgtOklab)
        let refLQuantiles = diffuseLightnessQuantiles(refOklab)
        let toneCurveL = ShotMatchPCHIP.fitUniformToneCurve(
            targetQuantiles: tgtLQuantiles,
            referenceQuantiles: refLQuantiles,
            slopeRange: ShotMatchParameters.toneCurveSlopeRange
        )

        // Step D: Regularized 2x2 Oklab MKL chroma transfer with optional skin weighting.
        var skinCenterLab = ShotMatchParameters.defaultSkinCenterLab
        var skinWeightScore = 0.0
        let tgtWeights: [Double]
        let refWeights: [Double]
        if options.skinAware {
            if bothHaveSkin {
                // Both frames contain skin: up-weight skin 2.5x so the linear map aligns skin accurately.
                tgtWeights = tgtSkinWeights.map { 1.0 + 1.5 * $0 }
                refWeights = refSkinWeights.map { 1.0 + 1.5 * $0 }
                let refSkinMean = weightedMeanLab(refOklab, weights: refSkinWeights)
                skinCenterLab = [refSkinMean.x, refSkinMean.y, refSkinMean.z]
                let support = max(tgtChromaSummary.skinFraction, refChromaSummary.skinFraction)
                let faceBoost = (targetFacesDetected > 0 && referenceFacesDetected > 0) ? 1.0 : 0.75
                skinWeightScore = min(1.0, max(0.25, support * 4.0) * faceBoost)
            } else if tgtHasSkin {
                // Only target contains skin: down-weight skin so background matching doesn't push skin off-axis.
                tgtWeights = tgtSkinWeights.map { max(0.25, 1.0 - 0.75 * $0) }
                refWeights = [Double](repeating: 1.0, count: refOklab.count)
                let tgtSkinMean = weightedMeanLab(tgtOklab, weights: tgtSkinWeights)
                skinCenterLab = [tgtSkinMean.x, tgtSkinMean.y, tgtSkinMean.z]
                skinWeightScore = 0.0
            } else {
                tgtWeights = [Double](repeating: 1.0, count: tgtOklab.count)
                refWeights = [Double](repeating: 1.0, count: refOklab.count)
            }
        } else {
            tgtWeights = [Double](repeating: 1.0, count: tgtOklab.count)
            refWeights = [Double](repeating: 1.0, count: refOklab.count)
        }

        let (meanSrc, covSrc) = weightedChromaMoments(tgtOklab, weights: tgtWeights)
        let (meanRef, covRef) = weightedChromaMoments(refOklab, weights: refWeights)
        let mkl = ShotMatchMKL.solve(
            sourceCovariance: covSrc,
            referenceCovariance: covRef,
            regularization: ShotMatchParameters.mklRegularization,
            eigenvalueRange: ShotMatchParameters.mklEigenvalueRange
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
            skinCenterLab: skinCenterLab,
            skinWeight: skinWeightScore
        )
    }

    // MARK: - Internal Math Helpers

    static func trimmedLog2Luminance(_ samples: [ShotMatchSample]) -> Double {
        var logs: [Double] = []
        logs.reserveCapacity(samples.count)
        for s in samples {
            let y = 0.2126 * Double(s.rgb.x) + 0.7152 * Double(s.rgb.y) + 0.0722 * Double(s.rgb.z)
            if y >= 0.005 && y <= 0.92 {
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
        let skinMeanRGB: SIMD3<Double>
        let skinFraction: Double
        let fallbackMeanRGB: SIMD3<Double>
        let fallbackWeight: Double
    }

    private static func chromaticitySummary(_ samples: [ShotMatchSample]) -> ChromaticitySummary {
        var neutralSum = SIMD3<Double>.zero
        var neutralWeight = 0.0
        var skinSum = SIMD3<Double>.zero
        var skinWeight = 0.0
        var fallbackSum = SIMD3<Double>.zero
        var fallbackWeight = 0.0
        var validCount = 0

        for s in samples {
            let rgb = SIMD3<Double>(Double(s.rgb.x), Double(s.rgb.y), Double(s.rgb.z))
            let y = ShotMatchOklab.luma(rgb)
            guard y >= 0.005, y <= 0.95, rgb.max() <= 1.25 else { continue }
            validCount += 1
            let lab = ShotMatchOklab.linearToOklab(rgb)
            let chroma = hypot(lab.y, lab.z)
            let wNeutral = 1.0 - smoothstep(0.025, 0.065, chroma)
            if wNeutral > 0 {
                neutralSum += rgb * wNeutral
                neutralWeight += wNeutral
            }
            let wSkin = Double(s.skinWeight)
            if wSkin > 0 {
                skinSum += rgb * wSkin
                skinWeight += wSkin
            }
            let wFallback = 1.0 / (1.0 + 10.0 * chroma)
            fallbackSum += rgb * wFallback
            fallbackWeight += wFallback
        }

        let denom = Double(max(1, validCount))
        return ChromaticitySummary(
            neutralMeanRGB: neutralWeight > 1e-6 ? neutralSum / neutralWeight : .zero,
            neutralFraction: neutralWeight / denom,
            skinMeanRGB: skinWeight > 1e-6 ? skinSum / skinWeight : .zero,
            skinFraction: skinWeight / denom,
            fallbackMeanRGB: fallbackWeight > 1e-6 ? fallbackSum / fallbackWeight : .zero,
            fallbackWeight: fallbackWeight
        )
    }

    private static func solveStepBWhiteBalance(
        target: ChromaticitySummary,
        reference: ChromaticitySummary,
        anchorOnSkin: Bool
    ) -> (warmth: Double, tint: Double) {
        let hasNeutral = target.neutralFraction >= 0.01 && reference.neutralFraction >= 0.01
        if anchorOnSkin {
            let skinWB = ShotMatchOklab.solveWhiteBalance(
                sourceRGB: target.skinMeanRGB,
                referenceRGB: reference.skinMeanRGB
            )
            if hasNeutral {
                let neutralWB = ShotMatchOklab.solveWhiteBalance(
                    sourceRGB: target.neutralMeanRGB,
                    referenceRGB: reference.neutralMeanRGB
                )
                return (
                    warmth: 0.70 * skinWB.warmth + 0.30 * neutralWB.warmth,
                    tint: 0.70 * skinWB.tint + 0.30 * neutralWB.tint
                )
            }
            return skinWB
        }
        if hasNeutral {
            return ShotMatchOklab.solveWhiteBalance(
                sourceRGB: target.neutralMeanRGB,
                referenceRGB: reference.neutralMeanRGB
            )
        }
        if target.fallbackWeight > 1e-6 && reference.fallbackWeight > 1e-6 {
            return ShotMatchOklab.solveWhiteBalance(
                sourceRGB: target.fallbackMeanRGB,
                referenceRGB: reference.fallbackMeanRGB
            )
        }
        return (0, 0)
    }

    private static func diffuseLightnessQuantiles(_ labs: [SIMD3<Double>]) -> [Double] {
        var diffuse: [Double] = []
        diffuse.reserveCapacity(labs.count)
        for lab in labs where lab.x.isFinite && lab.x >= 0 && lab.x <= 1.0 {
            diffuse.append(lab.x)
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
        weights: [Double]
    ) -> (mean: SIMD2<Double>, covariance: ShotMatchMatrix2x2) {
        var sumA = 0.0
        var sumB = 0.0
        var totalW = 0.0
        for (lab, w) in zip(labs, weights) where w > 0 && lab.y.isFinite && lab.z.isFinite {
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
        for (lab, w) in zip(labs, weights) where w > 0 && lab.y.isFinite && lab.z.isFinite {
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

public extension GradeEngine {
    /// Renders a target frame up to the exact Shot Match insertion point in `renderPicture`:
    /// after retouch, normalization/Auto (or built-in scene rendering) and lens corrections,
    /// framed/cropped to the visible region, and before `shotMatch`, display `adjustPicture`, `look`, and `styleLayers`.
    func renderForShotMatchTarget(
        _ sourceImage: CIImage,
        with sourceGrade: Grade,
        at time: Double? = nil,
        sourceScale: CGFloat = 1,
        pictureOwner: UUID? = nil
    ) -> CIImage {
        let image = retouched(sourceImage, spots: sourceGrade.retouch)
        var grade = sourceGrade
        grade.shotMatch = nil
        grade.look = nil
        grade.styleLayers = []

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

        var result: CIImage
        if grade.rendersScene {
            // Mirrors `renderPicture`'s `rendersScene` path right up to `applyShotMatch` (no creative look bloom).
            result = renderScene(image, with: grade, auto: auto, bloom: nil)
        } else {
            result = normalize(image, with: grade)
            if let auto { result = auto.apply(to: result) }
        }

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
        pictureOwner: UUID? = nil
    ) -> CIImage {
        switch mode {
        case .graded:
            return renderPicture(
                sourceImage,
                with: sourceGrade,
                at: time,
                showFullCanvas: false,
                sourceScale: sourceScale,
                pictureOwner: pictureOwner
            ).picture
        case .source:
            let image = retouched(sourceImage, spots: sourceGrade.retouch)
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
    static func shotMatchGradeHash(
        for grade: Grade,
        role: ShotMatchSampleRole,
        referenceMode: ShotMatchReference.Mode?,
        pictureOwner: UUID?
    ) -> String {
        struct GradeHashInput: Encodable {
            let role: String
            let referenceMode: String?
            let input: InputProfile
            let rendering: LogRendering
            let technicalLookID: UUID?
            let retouch: [RetouchSpot]
            let geometry: PictureGeometry
            let crop: String
            let cropRectangle: [Double]?
            let customCropRatio: Double?
            let autoMode: AutoMode?
            let autoAdjustment: AutoAdjustment?
            let autoBias: AutoBias?
            let picture: PictureAdjustments?
            let shotMatch: ShotMatchLayer?
            let lookID: UUID?
            let strength: Double?
            let styleLayers: [StyleLayerDecision]?
            let layerStyleIDs: [String: UUID]?
        }

        let rect: [Double]? = grade.cropRectangle.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        let effectivePicture = grade.effectivePicture(for: pictureOwner, includeAutoBias: true)
        let includeAuto = role == .target || referenceMode == .graded
        let includeFullGrade = role == .reference && referenceMode == .graded
        let includeScenePicture = role == .target && grade.rendersScene

        let payloadPicture: PictureAdjustments?
        if includeFullGrade {
            payloadPicture = effectivePicture
        } else if includeScenePicture {
            var sceneOnly = PictureAdjustments()
            sceneOnly.exposure = effectivePicture.exposure
            sceneOnly.warmth = effectivePicture.warmth
            sceneOnly.tint = effectivePicture.tint
            sceneOnly.contrast = effectivePicture.contrast
            sceneOnly.highlights = effectivePicture.highlights
            sceneOnly.shadows = effectivePicture.shadows
            payloadPicture = sceneOnly
        } else {
            payloadPicture = nil
        }

        let resolvedLayerIDs: [String: UUID]? = includeFullGrade
            ? Dictionary(uniqueKeysWithValues: grade.styleLayers.compactMap(\.styleKey).compactMap { key in
                grade.layerStyles[key].map { (key, $0.id) }
            })
            : nil

        let hashInput = GradeHashInput(
            role: role.rawValue,
            referenceMode: referenceMode?.rawValue,
            input: grade.input,
            rendering: grade.rendering,
            technicalLookID: grade.technicalLook?.id,
            retouch: grade.retouch,
            geometry: grade.geometry.normalized,
            crop: grade.crop.rawValue,
            cropRectangle: rect,
            customCropRatio: grade.customCropRatio,
            autoMode: includeAuto ? grade.autoMode : nil,
            autoAdjustment: includeAuto ? grade.autoAdjustment : nil,
            autoBias: includeAuto ? grade.autoBias : nil,
            picture: payloadPicture,
            shotMatch: includeFullGrade ? grade.effectiveShotMatch(for: pictureOwner) : nil,
            lookID: includeFullGrade ? grade.look?.id : nil,
            strength: includeFullGrade ? grade.strength : nil,
            styleLayers: includeFullGrade ? grade.styleLayers : nil,
            layerStyleIDs: resolvedLayerIDs
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(hashInput)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
