import Accelerate
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

/// On-device photo and video quality analyzer for Batch Culling (Plan 51).
///
/// Uses built-in Apple Vision + Accelerate frameworks (zero downloads) with persistent `AnalysisCache`
/// storage and bounded concurrency.
public actor CullAnalyzer {
    public static let featureID = "media.cull"
    public static let analysisLongEdge = 1024
    public static let minimumEmbeddedLongEdge = 640
    public static let videoSamplePositions: [Double] = [0.10, 0.30, 0.50, 0.70, 0.90]

    private let cache: AnalysisCache?
    private let maxConcurrency: Int

    private final class EngineBox: @unchecked Sendable {
        let engine = GradeEngine()
    }
    private let engineBox = EngineBox()

    public init(maxConcurrency: Int = 2) {
        self.cache = AnalysisCache.shared
        self.maxConcurrency = max(1, min(maxConcurrency, 4))
    }

    package init(cache: AnalysisCache?, maxConcurrency: Int = 2) {
        self.cache = cache
        self.maxConcurrency = max(1, min(maxConcurrency, 4))
    }

    /// Analyzes a single still or video file, reusing `AnalysisCache` unless `force` is true.
    ///
    /// Per-item decoding or Vision errors return a `CullAnalysis.failed(...)` result rather than throwing,
    /// while task cancellation propagates as `CancellationError`.
    public func analyze(_ url: URL, force: Bool = false) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        let fingerprint = SourceFingerprint(standardized)
        let key = fingerprint.flatMap(Self.cacheKey(for:))

        let generation: String?
        if !force, let cache, let key, let snapshot = try? cache.get([key]) {
            generation = snapshot.generation
            if let data = snapshot.hits[key],
               SourceFingerprint(standardized) == fingerprint,
               let cached = try? JSONDecoder().decode(CullAnalysis.self, from: data),
               cached.version == CullAnalysis.currentVersion,
               !cached.analysisFailed {
                return cached
            }
        } else {
            generation = try? cache?.generation()
        }

        try Task.checkCancellation()
        let analysis = try await Self.computeAnalysis(for: standardized, engineBox: engineBox)
        try Task.checkCancellation()

        if !analysis.analysisFailed,
           let cache, let key, let generation,
           SourceFingerprint(standardized) == fingerprint,
           let payload = try? JSONEncoder().encode(analysis) {
            try? cache.put(payload, for: key, generation: generation)
        }
        return analysis
    }

    /// Analyzes a batch of media URLs with bounded concurrency (default max 2 workers).
    ///
    /// Cache hits are resolved in one batched SQLite transaction before launching workers.
    /// Per-item failures yield `CullAnalysis.failed(...)` and never stall the remaining items.
    public func analyzeBatch(
        _ urls: [URL],
        force: Bool = false,
        onProgress: (@Sendable (Int, Int, URL, CullAnalysis) -> Void)? = nil
    ) async throws -> [URL: CullAnalysis] {
        try Task.checkCancellation()
        guard !urls.isEmpty else { return [:] }

        let total = urls.count
        var results: [URL: CullAnalysis] = [:]
        results.reserveCapacity(total)

        // Pre-compute fingerprints and cache keys once.
        var lookups: [URL: (fingerprint: SourceFingerprint, key: AnalysisCacheKey)] = [:]
        if cache != nil {
            for url in urls {
                try Task.checkCancellation()
                let standardized = url.standardizedFileURL
                if let fp = SourceFingerprint(standardized), let key = Self.cacheKey(for: fp) {
                    lookups[url] = (fp, key)
                }
            }
        }

        let generation: String?
        var completed = 0
        if !force, let cache, !lookups.isEmpty,
           let snapshot = try? cache.get(lookups.values.map(\.key)) {
            generation = snapshot.generation
            let decoder = JSONDecoder()
            for url in urls {
                try Task.checkCancellation()
                guard let lookup = lookups[url],
                      let data = snapshot.hits[lookup.key],
                      SourceFingerprint(url.standardizedFileURL) == lookup.fingerprint,
                      let decoded = try? decoder.decode(CullAnalysis.self, from: data),
                      decoded.version == CullAnalysis.currentVersion,
                      !decoded.analysisFailed else { continue }
                results[url] = decoded
                completed += 1
                onProgress?(completed, total, url, decoded)
            }
        } else {
            generation = try? cache?.generation()
        }

        let misses = urls.filter { results[$0] == nil }
        guard !misses.isEmpty else { return results }

        let workerLimit = min(maxConcurrency, misses.count)
        let box = engineBox
        let cacheHandle = cache
        let cacheGeneration = generation

        try await withThrowingTaskGroup(of: (URL, CullAnalysis).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < misses.count else { return }
                let target = misses[nextIndex]
                nextIndex += 1
                let lookup = lookups[target]
                group.addTask {
                    try Task.checkCancellation()
                    let analysis = try await Self.computeAnalysis(for: target.standardizedFileURL, engineBox: box)
                    try Task.checkCancellation()
                    if !analysis.analysisFailed,
                       let cacheHandle, let lookup, let cacheGeneration,
                       SourceFingerprint(target.standardizedFileURL) == lookup.fingerprint,
                       let payload = try? JSONEncoder().encode(analysis) {
                        try? cacheHandle.put(payload, for: lookup.key, generation: cacheGeneration)
                    }
                    return (target, analysis)
                }
            }

            for _ in 0..<workerLimit {
                enqueueNext()
            }

            while let (url, analysis) = try await group.next() {
                try Task.checkCancellation()
                results[url] = analysis
                completed += 1
                onProgress?(completed, total, url, analysis)
                enqueueNext()
            }
        }

        return results
    }

    /// Analyzes a single in-memory `CGImage` directly (useful for testing and direct frame scoring).
    public static func analyzeImage(_ cgImage: CGImage, captureDate: Date? = nil) throws -> CullAnalysis {
        try Task.checkCancellation()
        return try autoreleasepool {
            try analyzeCGImageSync(cgImage, captureDate: captureDate)
        }
    }

    // MARK: - Cache Key

    private struct CacheParameters: Encodable {
        let longEdge: Int
        let minimumEmbeddedLongEdge: Int
        let videoSamplePositions: [Double]
        let featurePrintRevision: Int
        let faceQualityRevision: Int
        let faceLandmarksRevision: Int
        let aestheticsAvailable: Bool
        let scoringSchemaVersion: Int
    }

    private static let modelVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let aes = CullScoring.isAestheticsAvailable ? 1 : 0
        return "macOS-\(os.majorVersion).\(os.minorVersion)-fp2-fcq3-fl3-aes\(aes)"
    }()

    package static func cacheKey(for fingerprint: SourceFingerprint) -> AnalysisCacheKey? {
        let params = CacheParameters(
            longEdge: analysisLongEdge,
            minimumEmbeddedLongEdge: minimumEmbeddedLongEdge,
            videoSamplePositions: videoSamplePositions,
            featurePrintRevision: VNGenerateImageFeaturePrintRequestRevision2,
            faceQualityRevision: VNDetectFaceCaptureQualityRequestRevision3,
            faceLandmarksRevision: VNDetectFaceLandmarksRequestRevision3,
            aestheticsAvailable: CullScoring.isAestheticsAvailable,
            scoringSchemaVersion: CullAnalysis.currentVersion
        )
        return try? AnalysisCacheKey(
            source: fingerprint,
            featureID: featureID,
            modelID: "apple-vision-cull",
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: CullAnalysis.currentVersion
        )
    }

    // MARK: - Media Analysis

    private static func computeAnalysis(for url: URL, engineBox: EngineBox) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let captureDate = await resolveCaptureDate(for: url)
        try Task.checkCancellation()

        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failed(captureDate: captureDate, reason: "File not found.")
        }

        do {
            if MediaFormats.isVideo(url) {
                return try await analyzeVideo(url, captureDate: captureDate, engineBox: engineBox)
            } else if MediaFormats.isStill(url) {
                return try await analyzeStill(url, captureDate: captureDate, engineBox: engineBox)
            } else {
                return .failed(captureDate: captureDate, reason: "Unsupported media format.")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed(captureDate: captureDate, reason: error.localizedDescription)
        }
    }

    private static func resolveCaptureDate(for url: URL) async -> Date? {
        if let metadata = try? await MediaMetadataReader.read(url), let date = metadata.captureDate {
            return date
        }
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    // MARK: - Still Decoding

    private static func analyzeStill(
        _ url: URL,
        captureDate: Date?,
        engineBox: EngineBox
    ) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let poster = try await PreviewMedia.poster(from: url, longEdge: analysisLongEdge)
        try Task.checkCancellation()

        return try autoreleasepool {
            let image: CGImage
            let posterExtent = poster.image.extent
            let posterLongEdge = max(posterExtent.width, posterExtent.height)

            if posterLongEdge < CGFloat(minimumEmbeddedLongEdge),
               let fallback = decodeFallbackStill(url, existingLongEdge: posterLongEdge, context: engineBox.engine.context) {
                image = fallback
            } else if let rendered = renderToSRGBCGImage(poster.image, context: engineBox.engine.context) {
                image = rendered
            } else {
                throw LuttyError.message("Could not render preview image for \(url.lastPathComponent).")
            }

            try Task.checkCancellation()
            return try analyzeCGImageSync(image, captureDate: captureDate)
        }
    }

    /// Fallback when embedded thumbnail long edge is below 640 px:
    /// uses `CIRAWFilter` at reduced scale for RAW files, or full `CGImageSource` decode for non-RAW files
    /// when the source image is actually larger than the embedded thumbnail.
    private static func decodeFallbackStill(
        _ url: URL,
        existingLongEdge: CGFloat,
        context: CIContext
    ) -> CGImage? {
        // RAW fallback via CIRAWFilter at reduced scale (long edge up to 1024 px).
        if let rawFilter = CIRAWFilter(imageURL: url) {
            let nativeSize = rawFilter.nativeSize
            let nativeLongEdge = max(nativeSize.width, nativeSize.height)
            if nativeLongEdge > existingLongEdge + 1 {
                if nativeLongEdge > CGFloat(analysisLongEdge) {
                    rawFilter.scaleFactor = Float(CGFloat(analysisLongEdge) / nativeLongEdge)
                }
                if let output = rawFilter.outputImage {
                    let scaled = PreviewMedia.scaled(output, longEdge: analysisLongEdge)
                    return renderToSRGBCGImage(scaled, context: context)
                }
            }
            return nil
        }

        // Non-RAW fallback: check if the full image is larger than the tiny embedded thumbnail.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let fullW = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let fullH = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        guard max(fullW, fullH) > Double(existingLongEdge) + 1 else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: analysisLongEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            return nil
        }
        return decoded
    }

    private static func renderToSRGBCGImage(_ ciImage: CIImage, context: CIContext) -> CGImage? {
        let extent = ciImage.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let aligned = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let targetBounds = CGRect(origin: .zero, size: extent.size)
        return context.createCGImage(aligned, from: targetBounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

    // MARK: - Video Decoding & Aggregation

    private static func analyzeVideo(
        _ url: URL,
        captureDate: Date?,
        engineBox: EngineBox
    ) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let asset = try await MediaFormats.prepareVideoAsset(url)
        let duration = try await asset.load(.duration)
        let durationSeconds = duration.seconds
        guard duration.isNumeric, durationSeconds.isFinite, durationSeconds > 0 else {
            throw LuttyError.message("Video duration is unavailable for \(url.lastPathComponent).")
        }

        await PreviewMedia.CameraLogTags.shared.inspect(url)
        let inputProfile = PreviewMedia.defaultInput(for: url, inherited: nil)
        let isLog = inputProfile.isLog
        var logGrade = Grade()
        if isLog {
            logGrade.input = inputProfile
            logGrade.rendering = .standard
            logGrade.autoMode = .off
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: analysisLongEdge, height: analysisLongEdge)
        let toleranceSeconds = min(0.5, durationSeconds * 0.04)
        let tolerance = CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var frameAnalyses: [CullAnalysis] = []
        frameAnalyses.reserveCapacity(videoSamplePositions.count)

        for fraction in videoSamplePositions {
            try Task.checkCancellation()
            let sampleTime = CMTime(seconds: durationSeconds * fraction, preferredTimescale: 600)
            guard let rawFrame = try? await generator.image(at: sampleTime).image else {
                continue
            }
            try Task.checkCancellation()
            let frameResult: CullAnalysis? = autoreleasepool {
                let preparedFrame: CGImage
                if isLog {
                    let ciInput = CIImage(cgImage: rawFrame)
                    let rendered = engineBox.engine.render(ciInput, with: logGrade, includeText: false)
                    guard let displayImage = renderToSRGBCGImage(rendered, context: engineBox.engine.context) else {
                        return nil
                    }
                    preparedFrame = displayImage
                } else {
                    preparedFrame = rawFrame
                }
                return try? analyzeCGImageSync(preparedFrame, captureDate: captureDate)
            }
            if let frameResult {
                frameAnalyses.append(frameResult)
            }
        }

        guard !frameAnalyses.isEmpty else {
            throw LuttyError.message("Could not extract any frames from \(url.lastPathComponent).")
        }

        return aggregateVideoFrames(frameAnalyses, captureDate: captureDate)
    }

    private static func aggregateVideoFrames(_ frames: [CullAnalysis], captureDate: Date?) -> CullAnalysis {
        let sorted = frames.sorted { $0.compositeScore > $1.compositeScore }
        let best = sorted[0]
        let top = Array(sorted.prefix(2))
        let count = Float(top.count)

        let avgSharpness = top.map(\.sharpnessScore).reduce(0, +) / count
        let faceSharpnessValues = top.compactMap(\.faceSharpnessScore)
        let avgFaceSharpness: Float? = faceSharpnessValues.isEmpty
            ? nil
            : faceSharpnessValues.reduce(0, +) / Float(faceSharpnessValues.count)

        let aestheticsValues = top.compactMap(\.aestheticsScore)
        let avgAesthetics: Float? = aestheticsValues.isEmpty
            ? nil
            : aestheticsValues.reduce(0, +) / Float(aestheticsValues.count)

        let utilityValues = top.compactMap(\.isUtility)
        let isUtility: Bool? = utilityValues.isEmpty ? nil : utilityValues.allSatisfy { $0 }

        let avgClipped = top.map(\.clippedHighlights).reduce(0, +) / count
        let avgCrushed = top.map(\.crushedShadows).reduce(0, +) / count
        let avgMean = top.map(\.meanLuminance).reduce(0, +) / count

        let exposure = CullScoring.evaluateExposure(
            clippedHighlights: avgClipped,
            crushedShadows: avgCrushed,
            meanLuminance: avgMean
        )
        let primaryFaceHeight = best.faces.max(by: { $0.area < $1.area })?.boundingBox.height
        let blurry = CullScoring.isBlurry(
            sharpnessScore: avgSharpness,
            faceSharpnessScore: avgFaceSharpness,
            primaryFaceHeight: primaryFaceHeight
        )
        let composite = CullScoring.compositeScore(
            aestheticsScore: avgAesthetics,
            isUtility: isUtility,
            sharpnessNorm: avgSharpness,
            exposureNorm: exposure.exposureNorm,
            faces: best.faces
        )

        return CullAnalysis(
            version: CullAnalysis.currentVersion,
            aestheticsScore: avgAesthetics,
            isUtility: isUtility,
            sharpnessScore: avgSharpness,
            faceSharpnessScore: avgFaceSharpness,
            isBlurry: blurry,
            clippedHighlights: avgClipped,
            crushedShadows: avgCrushed,
            meanLuminance: avgMean,
            isOverexposed: exposure.isOverexposed,
            isUnderexposed: exposure.isUnderexposed,
            faces: best.faces,
            compositeScore: composite,
            featurePrintData: best.featurePrintData,
            captureDate: captureDate,
            analysisFailed: false,
            failureReason: nil
        )
    }

    // MARK: - Single-Image Vision + vImage Pipeline

    private static func analyzeCGImageSync(_ cgImage: CGImage, captureDate: Date?) throws -> CullAnalysis {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Image has empty dimensions.")
        }

        // 1. Batched Vision requests sharing one image pyramid.
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let featurePrintRequest = VNGenerateImageFeaturePrintRequest()
        featurePrintRequest.revision = VNGenerateImageFeaturePrintRequestRevision2

        let faceQualityRequest = VNDetectFaceCaptureQualityRequest()
        faceQualityRequest.revision = VNDetectFaceCaptureQualityRequestRevision3

        var primaryRequests: [VNRequest] = [featurePrintRequest, faceQualityRequest]
        var aestheticsRequestBox: AnyObject?
        if #available(macOS 15.0, *) {
            let aestheticsRequest = VNCalculateImageAestheticsScoresRequest()
            primaryRequests.append(aestheticsRequest)
            aestheticsRequestBox = aestheticsRequest
        }

        try handler.perform(primaryRequests)

        var featurePrintData: Data?
        if let observation = featurePrintRequest.results?.first as? VNFeaturePrintObservation {
            featurePrintData = try? NSKeyedArchiver.archivedData(
                withRootObject: observation,
                requiringSecureCoding: true
            )
        }

        var aestheticsScore: Float?
        var isUtility: Bool?
        if #available(macOS 15.0, *),
           let aestheticsRequest = aestheticsRequestBox as? VNCalculateImageAestheticsScoresRequest,
           let observation = aestheticsRequest.results?.first as? VNImageAestheticsScoresObservation {
            if observation.overallScore.isFinite {
                aestheticsScore = max(-1, min(1, observation.overallScore))
            }
            isUtility = observation.isUtility
        }

        // 2. Face landmarks (Revision 3, 76-point constellation) only when faces were found.
        let rawFaces = faceQualityRequest.results ?? []
        let faces: [CullFace]
        if !rawFaces.isEmpty {
            let landmarksRequest = VNDetectFaceLandmarksRequest()
            landmarksRequest.revision = VNDetectFaceLandmarksRequestRevision3
            landmarksRequest.constellation = .constellation76Points
            landmarksRequest.inputFaceObservations = rawFaces
            try? handler.perform([landmarksRequest])
            let landmarkResults = landmarksRequest.results ?? []
            let landmarksByUUID = Dictionary(
                landmarkResults.map { ($0.uuid, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let imageSize = CGSize(width: width, height: height)

            faces = rawFaces.enumerated().map { index, face in
                let matched = landmarksByUUID[face.uuid]
                    ?? (index < landmarkResults.count ? landmarkResults[index] : nil)
                let yawDegrees = face.yaw.map { Float($0.doubleValue * 180.0 / .pi) }
                let leftRegion = matched?.landmarks?.leftEye
                let rightRegion = matched?.landmarks?.rightEye
                let leftPoints = leftRegion?.pointsInImage(imageSize: imageSize)
                let rightPoints = rightRegion?.pointsInImage(imageSize: imageSize)
                let leftPrecisions = leftRegion?.precisionEstimatesPerPoint
                let rightPrecisions = rightRegion?.precisionEstimatesPerPoint

                let eyeEval = CullScoring.evaluateEyesClosed(
                    boundingBox: face.boundingBox,
                    yawDegrees: yawDegrees,
                    leftEyePoints: leftPoints,
                    rightEyePoints: rightPoints,
                    leftEyePrecisions: leftPrecisions,
                    rightEyePrecisions: rightPrecisions
                )
                return CullFace(
                    boundingBox: face.boundingBox,
                    captureQuality: face.faceCaptureQuality,
                    leftEyeEAR: eyeEval.leftEAR,
                    rightEyeEAR: eyeEval.rightEAR,
                    eyesClosed: eyeEval.eyesClosed,
                    yawDegrees: yawDegrees
                )
            }
        } else {
            faces = []
        }

        // 3. Accelerate vImage sharpness and exposure metrics on 8-bit sRGB luminance.
        let primaryFace = faces.max(by: { $0.area < $1.area })
        let pixelMetrics = try computeVImageMetrics(cgImage: cgImage, primaryFaceBox: primaryFace?.boundingBox)

        let frameSharpness = pixelMetrics.frameSharpness
        let faceSharpness = pixelMetrics.faceSharpness
        let sharpnessScore: Float = if let faceSharpness {
            CullScoring.clamp01(0.70 * faceSharpness + 0.30 * frameSharpness)
        } else {
            frameSharpness
        }

        let exposure = CullScoring.evaluateExposure(
            clippedHighlights: pixelMetrics.clippedHighlights,
            crushedShadows: pixelMetrics.crushedShadows,
            meanLuminance: pixelMetrics.meanLuminance
        )
        let blurry = CullScoring.isBlurry(
            sharpnessScore: sharpnessScore,
            faceSharpnessScore: faceSharpness,
            primaryFaceHeight: primaryFace?.boundingBox.height
        )
        let composite = CullScoring.compositeScore(
            aestheticsScore: aestheticsScore,
            isUtility: isUtility,
            sharpnessNorm: sharpnessScore,
            exposureNorm: exposure.exposureNorm,
            faces: faces
        )

        return CullAnalysis(
            version: CullAnalysis.currentVersion,
            aestheticsScore: aestheticsScore,
            isUtility: isUtility,
            sharpnessScore: sharpnessScore,
            faceSharpnessScore: faceSharpness,
            isBlurry: blurry,
            clippedHighlights: pixelMetrics.clippedHighlights,
            crushedShadows: pixelMetrics.crushedShadows,
            meanLuminance: pixelMetrics.meanLuminance,
            isOverexposed: exposure.isOverexposed,
            isUnderexposed: exposure.isUnderexposed,
            faces: faces,
            compositeScore: composite,
            featurePrintData: featurePrintData,
            captureDate: captureDate,
            analysisFailed: false,
            failureReason: nil
        )
    }

    // MARK: - Accelerate vImage Sharpness & Exposure

    private struct PixelMetrics {
        let frameSharpness: Float
        let faceSharpness: Float?
        let clippedHighlights: Float
        let crushedShadows: Float
        let meanLuminance: Float
    }

    private static func computeVImageMetrics(
        cgImage: CGImage,
        primaryFaceBox: CGRect?
    ) throws -> PixelMetrics {
        let width = cgImage.width
        let height = cgImage.height
        let pixelCount = width * height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Invalid image dimensions for vImage analysis.")
        }

        // Draw into an 8-bit XRGB (ARGB8888, alpha skipped first) sRGB buffer so channel layout is invariant.
        let bytesPerRow = width * 4
        var argbBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let drew = argbBytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: GradeEngine.sRGB,
                      bitmapInfo: bitmapInfo
                  ) else { return false }
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else {
            throw LuttyError.message("Could not rasterize image for quality metrics.")
        }

        // Convert ARGB8888 -> Rec.709 luminance Planar8 using vImage matrix multiply.
        var lumaBytes = [UInt8](repeating: 0, count: pixelCount)
        var histogram = [vImagePixelCount](repeating: 0, count: 256)

        // Matrix order corresponds to ARGB channels: [A, R, G, B] = [0, 0.2126, 0.7152, 0.0722] * 256.
        let lumaMatrix: [Int16] = [0, 54, 183, 19]
        let matrixError: vImage_Error = argbBytes.withUnsafeMutableBytes { srcRaw in
            lumaBytes.withUnsafeMutableBytes { dstRaw in
                var srcBuffer = vImage_Buffer(
                    data: srcRaw.baseAddress!,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                var dstBuffer = vImage_Buffer(
                    data: dstRaw.baseAddress!,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                let err1 = vImageMatrixMultiply_ARGB8888ToPlanar8(
                    &srcBuffer,
                    &dstBuffer,
                    lumaMatrix,
                    256,
                    nil,
                    0,
                    vImage_Flags(kvImageNoFlags)
                )
                guard err1 == kvImageNoError else { return err1 }
                return histogram.withUnsafeMutableBufferPointer { histBuf in
                    vImageHistogramCalculation_Planar8(
                        &dstBuffer,
                        histBuf.baseAddress!,
                        vImage_Flags(kvImageNoFlags)
                    )
                }
            }
        }
        guard matrixError == kvImageNoError else {
            throw LuttyError.message("vImage luminance histogram failed (\(matrixError)).")
        }

        let total = Double(pixelCount)
        let clippedCount = histogram[252] + histogram[253] + histogram[254] + histogram[255]
        let crushedCount = histogram[0] + histogram[1] + histogram[2] + histogram[3]
        var weightedSum: Double = 0
        for bin in 0..<256 {
            weightedSum += Double(bin) * Double(histogram[bin])
        }
        let clippedHighlights = Float(Double(clippedCount) / total)
        let crushedShadows = Float(Double(crushedCount) / total)
        let meanLuminance = Float(weightedSum / (255.0 * total))

        // Sharpness: Planar8 -> PlanarF [0, 255], then 3x3 Laplacian and Sobel X/Y convolutions.
        var lumaFloat = [Float](repeating: 0, count: pixelCount)
        var laplacian = [Float](repeating: 0, count: pixelCount)
        var sobelX = [Float](repeating: 0, count: pixelCount)
        var sobelY = [Float](repeating: 0, count: pixelCount)

        var laplacianKernel: [Float] = [
            0,  1, 0,
            1, -4, 1,
            0,  1, 0,
        ]
        var sobelXKernel: [Float] = [
            -1, 0, 1,
            -2, 0, 2,
            -1, 0, 1,
        ]
        var sobelYKernel: [Float] = [
            -1, -2, -1,
             0,  0,  0,
             1,  2,  1,
        ]

        let floatRowBytes = width * MemoryLayout<Float>.stride
        let convError: vImage_Error = lumaBytes.withUnsafeMutableBytes { srcRaw in
            lumaFloat.withUnsafeMutableBytes { floatRaw in
                laplacian.withUnsafeMutableBytes { lapRaw in
                    sobelX.withUnsafeMutableBytes { sxRaw in
                        sobelY.withUnsafeMutableBytes { syRaw in
                            var src8 = vImage_Buffer(
                                data: srcRaw.baseAddress!,
                                height: vImagePixelCount(height),
                                width: vImagePixelCount(width),
                                rowBytes: width
                            )
                            var srcF = vImage_Buffer(
                                data: floatRaw.baseAddress!,
                                height: vImagePixelCount(height),
                                width: vImagePixelCount(width),
                                rowBytes: floatRowBytes
                            )
                            var lapBuf = vImage_Buffer(
                                data: lapRaw.baseAddress!,
                                height: vImagePixelCount(height),
                                width: vImagePixelCount(width),
                                rowBytes: floatRowBytes
                            )
                            var sxBuf = vImage_Buffer(
                                data: sxRaw.baseAddress!,
                                height: vImagePixelCount(height),
                                width: vImagePixelCount(width),
                                rowBytes: floatRowBytes
                            )
                            var syBuf = vImage_Buffer(
                                data: syRaw.baseAddress!,
                                height: vImagePixelCount(height),
                                width: vImagePixelCount(width),
                                rowBytes: floatRowBytes
                            )
                            let errConvert = vImageConvert_Planar8toPlanarF(
                                &src8,
                                &srcF,
                                255.0,
                                0.0,
                                vImage_Flags(kvImageNoFlags)
                            )
                            guard errConvert == kvImageNoError else { return errConvert }
                            let errLap = vImageConvolve_PlanarF(
                                &srcF,
                                &lapBuf,
                                nil,
                                0,
                                0,
                                &laplacianKernel,
                                3,
                                3,
                                0,
                                vImage_Flags(kvImageEdgeExtend)
                            )
                            guard errLap == kvImageNoError else { return errLap }
                            let errSX = vImageConvolve_PlanarF(
                                &srcF,
                                &sxBuf,
                                nil,
                                0,
                                0,
                                &sobelXKernel,
                                3,
                                3,
                                0,
                                vImage_Flags(kvImageEdgeExtend)
                            )
                            guard errSX == kvImageNoError else { return errSX }
                            return vImageConvolve_PlanarF(
                                &srcF,
                                &syBuf,
                                nil,
                                0,
                                0,
                                &sobelYKernel,
                                3,
                                3,
                                0,
                                vImage_Flags(kvImageEdgeExtend)
                            )
                        }
                    }
                }
            }
        }
        guard convError == kvImageNoError else {
            throw LuttyError.message("vImage sharpness convolution failed (\(convError)).")
        }

        let insetX = width > 2 ? 1..<(width - 1) : 0..<width
        let insetY = height > 2 ? 1..<(height - 1) : 0..<height
        let frameSharpness = regionSharpness(
            laplacian: laplacian,
            sobelX: sobelX,
            sobelY: sobelY,
            width: width,
            xRange: insetX,
            yRange: insetY
        )

        var faceSharpness: Float?
        if let faceBox = primaryFaceBox {
            // Vision bounding boxes use bottom-left origin; top-down pixel buffer uses top-left origin.
            let x0 = max(insetX.lowerBound, Int(floor(faceBox.minX * CGFloat(width))))
            let x1 = min(insetX.upperBound, Int(ceil(faceBox.maxX * CGFloat(width))))
            let y0 = max(insetY.lowerBound, Int(floor((1.0 - faceBox.maxY) * CGFloat(height))))
            let y1 = min(insetY.upperBound, Int(ceil((1.0 - faceBox.minY) * CGFloat(height))))
            if x1 - x0 >= 4, y1 - y0 >= 4 {
                faceSharpness = regionSharpness(
                    laplacian: laplacian,
                    sobelX: sobelX,
                    sobelY: sobelY,
                    width: width,
                    xRange: x0..<x1,
                    yRange: y0..<y1
                )
            }
        }

        return PixelMetrics(
            frameSharpness: frameSharpness,
            faceSharpness: faceSharpness,
            clippedHighlights: clippedHighlights,
            crushedShadows: crushedShadows,
            meanLuminance: meanLuminance
        )
    }

    private static func regionSharpness(
        laplacian: [Float],
        sobelX: [Float],
        sobelY: [Float],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Float {
        let count = (xRange.upperBound - xRange.lowerBound) * (yRange.upperBound - yRange.lowerBound)
        guard count > 0 else { return 0 }

        var lapSum: Double = 0
        var lapSqSum: Double = 0
        var sobelMagSum: Double = 0

        for y in yRange {
            let rowStart = y * width
            for x in xRange {
                let idx = rowStart + x
                let l = Double(laplacian[idx])
                lapSum += l
                lapSqSum += l * l
                let gx = Double(sobelX[idx])
                let gy = Double(sobelY[idx])
                sobelMagSum += hypot(gx, gy)
            }
        }

        let n = Double(count)
        let lapMean = lapSum / n
        let lapVariance = max(0, (lapSqSum / n) - (lapMean * lapMean))
        let lapStd = Float(sqrt(lapVariance))
        // Divide Sobel magnitude by 4 so a unit step has gradient ~1x pixel delta.
        let sobelMean = Float((sobelMagSum / n) / 4.0)
        return CullScoring.sharpnessScore(laplacianStd: lapStd, sobelMean: sobelMean)
    }
}
