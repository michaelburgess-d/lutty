@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
@preconcurrency import CoreMedia
import Foundation
import ImageIO
import LuttyCollection
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime
import Vision

/// One continuous appearance of the same on-screen words.
public struct ScreenTextStretch: Codable, Equatable, Sendable {
    /// First sampled frame time in the stretch. Nil for a photo.
    public var start: Double?
    /// Last sampled frame time in the stretch. Nil for a photo.
    public var end: Double?
    /// Recognised lines in reading order.
    public var lines: [String]

    public init(start: Double? = nil, end: Double? = nil, lines: [String]) {
        self.start = start
        self.end = end
        self.lines = lines
    }
}

/// On-screen text read from one photo or film, ready to cache and search locally.
public struct ScreenTextDocument: Codable, Equatable, Sendable {
    public var version: Int
    /// Maximum seconds between sampled frames, or 0 for a photo or single frame.
    public var interval: Double
    public var stretches: [ScreenTextStretch]

    public init(version: Int = ScreenText.schemaVersion, interval: Double, stretches: [ScreenTextStretch]) {
        self.version = version
        self.interval = interval
        self.stretches = stretches
    }
}

/// Reads words shown in a photo or film frames on this Mac with Vision, caching each file's stretches in
/// `AnalysisCache` by file identity. Recognised text never leaves this Mac and is never logged.
public enum ScreenText {
    public static let featureID = "media.screen-text"
    public static let modelID = "apple-vision-recognize-text"
    public static let schemaVersion = 2
    public static let defaultLongEdge = 1920
    /// Frames are compared at this size, where one changed digit in a caption still covers several cells.
    static let lumaWidth = 480
    static let lumaHeight = 270
    static let lumaMeanThreshold = 0.012
    static let lumaChangedCellThreshold = 10
    /// This many changed cells close together are read again. Noise and compression change cells here and there.
    static let lumaBlock = 16
    static let lumaChangedCellsInBlock = 8

    private static let recognitionRevision = VNRecognizeTextRequestRevision3

    private static let modelVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS-\(os.majorVersion).\(os.minorVersion)-ocr-rev\(recognitionRevision)"
    }()

    private struct CacheParameters: Encodable {
        let kind: String
        let longEdge: Int
        let secondsPerSample: Double
        let minSamples: Int
        let maxSamples: Int
        let languages: [String]
        let revision: Int
        let schemaVersion: Int
    }

    package static func cacheKey(
        for fingerprint: SourceFingerprint,
        kind: CollectionSource.Kind,
        longEdge: Int = defaultLongEdge,
        languages: [String] = Locale.preferredLanguages
    ) -> AnalysisCacheKey? {
        let params = CacheParameters(
            kind: kind.rawValue,
            longEdge: max(1, longEdge),
            secondsPerSample: SemanticIndexer.secondsPerVideoSample,
            minSamples: SemanticIndexer.minVideoSampleFrames,
            maxSamples: SemanticIndexer.maxVideoSampleFrames,
            languages: languages,
            revision: recognitionRevision,
            schemaVersion: schemaVersion
        )
        return try? AnalysisCacheKey(
            source: fingerprint,
            featureID: featureID,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: schemaVersion
        )
    }

    /// Returns cached on-screen text for `url`, or reads and caches it when the file is new or changed.
    /// Cancelled reads never write partial results.
    public static func read(
        _ url: URL,
        kind: CollectionSource.Kind,
        longEdge: Int = defaultLongEdge
    ) async throws -> ScreenTextDocument {
        try await read(url, kind: kind, longEdge: longEdge, cache: AnalysisCache.shared)
    }

    package static func read(
        _ url: URL,
        kind: CollectionSource.Kind,
        longEdge: Int = defaultLongEdge,
        cache: AnalysisCache?,
        languages: [String] = Locale.preferredLanguages
    ) async throws -> ScreenTextDocument {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        let fingerprint = SourceFingerprint(standardized)
        let key = fingerprint.flatMap {
            cacheKey(for: $0, kind: kind, longEdge: longEdge, languages: languages)
        }

        let generation: String?
        if let cache, let key {
            if let snapshot = try? cache.get([key]) {
                generation = snapshot.generation
                if let data = snapshot.hits[key],
                   let cached = try? JSONDecoder().decode(ScreenTextDocument.self, from: data),
                   cached.version == schemaVersion {
                    return cached
                }
            } else {
                generation = try? cache.generation()
            }
        } else {
            generation = nil
        }

        try Task.checkCancellation()
        let document: ScreenTextDocument = switch kind {
        case .photo:
            try readPhoto(at: standardized, longEdge: longEdge, languages: languages)
        case .film:
            try await readFilm(at: standardized, longEdge: longEdge, languages: languages)
        }

        try Task.checkCancellation()
        // Re-check file identity so a file replaced mid-read is not cached under its old fingerprint.
        if let cache, let key, SourceFingerprint(standardized) == fingerprint,
           let data = try? JSONEncoder().encode(document),
           Int64(data.count) <= AnalysisCache.maximumPayloadBytes {
            try? cache.put(data, for: key, generation: generation)
        }
        return document
    }

    /// Finds the first matching line (or pair of neighbouring lines) in `stretch` using `FrameSearch.matches`,
    /// so on-screen text follows the same matching rules as subtitles.
    public static func firstMatch(in stretch: ScreenTextStretch, query: String) throws -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !stretch.lines.isEmpty else { return nil }
        let start = stretch.start ?? 0
        let end = stretch.end ?? start
        let cues = stretch.lines.enumerated().map { index, line in
            FrameCue(id: index + 1, number: index + 1, start: start, end: end, text: line)
        }
        return try FrameSearch.matches(cues, text: trimmed, adjacent: true).first?.label
    }

    // MARK: - Reading

    private static func readPhoto(
        at url: URL,
        longEdge: Int,
        languages: [String]
    ) throws -> ScreenTextDocument {
        try Task.checkCancellation()
        return try autoreleasepool {
            guard let image = loadStillCGImage(at: url, longEdge: longEdge) else {
                throw LuttyError.message("Could not decode image \(url.lastPathComponent).")
            }
            try Task.checkCancellation()
            let lines = try recogniseText(in: image, languages: languages)
            try Task.checkCancellation()
            let stretches = lines.isEmpty ? [] : [ScreenTextStretch(start: nil, end: nil, lines: lines)]
            return ScreenTextDocument(version: schemaVersion, interval: 0, stretches: stretches)
        }
    }

    private static func readFilm(
        at url: URL,
        longEdge: Int,
        languages: [String]
    ) async throws -> ScreenTextDocument {
        try Task.checkCancellation()
        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isMatroska(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset()
        } else {
            prepared = nil
            asset = AVURLAsset(url: url, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
        }
        defer { _ = prepared }

        let durationSeconds: Double = try await withTaskCancellationHandler {
            let cmDuration = try await asset.load(.duration)
            guard cmDuration.isNumeric, cmDuration.seconds.isFinite, cmDuration.seconds > 0 else {
                return 0
            }
            return cmDuration.seconds
        } onCancel: {
            asset.cancelLoading()
        }
        try Task.checkCancellation()

        let requestedTimes = SemanticIndexer.sampleTimes(duration: durationSeconds)
        let step = requestedTimes.count >= 2 ? (requestedTimes[1] - requestedTimes[0]) : durationSeconds
        let toleranceSeconds = max(0.01, min(0.25, step * 0.25))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longEdge, height: longEdge)
        let tolerance = CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        defer { generator.cancelAllCGImageGeneration() }

        var samples: [(time: Double, lines: [String])] = []
        samples.reserveCapacity(requestedTimes.count)
        var lastActualTime: Double?
        var lastRecognisedLuma: [UInt8]?
        var lastRecognisedLines: [String] = []
        var firstError: Error?

        for requested in requestedTimes {
            try Task.checkCancellation()
            let decoded: (image: CGImage, actualTime: CMTime)
            do {
                decoded = try await copyFrame(from: generator, at: requested)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstError == nil { firstError = error }
                continue
            }
            try Task.checkCancellation()

            guard decoded.actualTime.isNumeric,
                  decoded.actualTime.seconds.isFinite,
                  decoded.actualTime.seconds >= 0 else {
                continue
            }
            let actualSeconds = decoded.actualTime.seconds
            if let previous = lastActualTime, actualSeconds <= previous + 1e-6 {
                continue
            }

            let stepResult = try processFrame(
                decoded.image,
                lastRecognisedLuma: lastRecognisedLuma,
                lastRecognisedLines: lastRecognisedLines,
                languages: languages
            )
            lastActualTime = actualSeconds
            if stepResult.recognised {
                lastRecognisedLuma = stepResult.luma
                lastRecognisedLines = stepResult.lines
            }
            samples.append((time: actualSeconds, lines: stepResult.lines))
        }

        try Task.checkCancellation()
        guard !samples.isEmpty else {
            if let firstError { throw firstError }
            throw LuttyError.message("Could not read frames from \(url.lastPathComponent).")
        }

        let interval = zip(samples.dropFirst(), samples).map { $0.time - $1.time }.max() ?? 0
        let stretches = mergeStretches(samples)
        return ScreenTextDocument(version: schemaVersion, interval: interval, stretches: stretches)
    }

    // MARK: - Frame Decoding & Vision

    private static func copyFrame(
        from generator: AVAssetImageGenerator,
        at seconds: Double
    ) async throws -> (image: CGImage, actualTime: CMTime) {
        try Task.checkCancellation()
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        return try await withTaskCancellationHandler {
            let (image, actualTime) = try await generator.image(at: time)
            return (image: image, actualTime: actualTime)
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    private static func loadStillCGImage(at url: URL, longEdge: Int) -> CGImage? {
        // Always decode from the primary image so an embedded low-res EXIF thumbnail never hides small text.
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, longEdge),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) {
                return image
            }
        }
        guard let ciImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
              !ciImage.extent.isEmpty, !ciImage.extent.isInfinite else {
            return nil
        }
        let scaled = PreviewMedia.scaled(ciImage, longEdge: longEdge)
        let extent = scaled.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let aligned = extent.origin == .zero
            ? scaled
            : scaled.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        return SharedCIContexts.sRGBNoCache.createCGImage(
            aligned,
            from: CGRect(origin: .zero, size: extent.size),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
    }

    private static func processFrame(
        _ image: CGImage,
        lastRecognisedLuma: [UInt8]?,
        lastRecognisedLines: [String],
        languages: [String]
    ) throws -> (lines: [String], recognised: Bool, luma: [UInt8]?) {
        try autoreleasepool {
            try Task.checkCancellation()
            let luma = lumaThumbnail(of: image)
            // Compare against the last recognised frame so slow drift still triggers a fresh read.
            if let luma, let previous = lastRecognisedLuma,
               areFramesNearlySame(previous, luma) {
                return (lines: lastRecognisedLines, recognised: false, luma: nil)
            }
            let lines = try recogniseText(in: image, languages: languages)
            return (lines: lines, recognised: true, luma: luma)
        }
    }

    private static func recogniseText(in image: CGImage, languages: [String]) throws -> [String] {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else {
            throw LuttyError.message("Image has empty dimensions.")
        }
        let request = VNRecognizeTextRequest()
        request.revision = recognitionRevision
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let resolved = resolvedRecognitionLanguages(for: request, preferred: languages)
        if !resolved.isEmpty {
            request.recognitionLanguages = resolved
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        try Task.checkCancellation()
        guard let observations = request.results, !observations.isEmpty else {
            return []
        }
        var lines: [String] = []
        lines.reserveCapacity(observations.count)
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                lines.append(text)
            }
        }
        return lines
    }

    private static func resolvedRecognitionLanguages(
        for request: VNRecognizeTextRequest,
        preferred: [String]
    ) -> [String] {
        guard !preferred.isEmpty else { return [] }
        guard let supported = try? request.supportedRecognitionLanguages(), !supported.isEmpty else {
            return preferred
        }
        var matched: [String] = []
        var seen: Set<String> = []
        for language in preferred {
            let candidate: String?
            if supported.contains(language) {
                candidate = language
            } else {
                let base = language.split(separator: "-").first.map(String.init) ?? language
                candidate = supported.first { $0 == base || $0.hasPrefix(base + "-") }
            }
            if let candidate, seen.insert(candidate).inserted {
                matched.append(candidate)
            }
        }
        return matched
    }

    // MARK: - Luma Comparison & Stretch Merging

    private static func lumaThumbnail(of image: CGImage) -> [UInt8]? {
        let width = lumaWidth
        let height = lumaHeight
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    static func areFramesNearlySame(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count, lhs.count == lumaWidth * lumaHeight else { return false }
        let across = (lumaWidth + lumaBlock - 1) / lumaBlock
        var changed = [Int](repeating: 0, count: across * ((lumaHeight + lumaBlock - 1) / lumaBlock))
        var total = 0
        for index in lhs.indices {
            let difference = abs(Int(lhs[index]) - Int(rhs[index]))
            total += difference
            if difference >= lumaChangedCellThreshold {
                changed[index / lumaWidth / lumaBlock * across + index % lumaWidth / lumaBlock] += 1
            }
        }
        return Double(total) / (Double(lhs.count) * 255) < lumaMeanThreshold
            && changed.allSatisfy { $0 < lumaChangedCellsInBlock }
    }

    static func mergeStretches(_ samples: [(time: Double, lines: [String])]) -> [ScreenTextStretch] {
        var stretches: [ScreenTextStretch] = []
        var activeKey: [String]?
        for sample in samples {
            let key = wordKey(for: sample.lines)
            guard !key.isEmpty else {
                activeKey = nil
                continue
            }
            if activeKey == key, !stretches.isEmpty {
                let last = stretches.count - 1
                let currentEnd = stretches[last].end ?? sample.time
                stretches[last].end = max(currentEnd, sample.time)
            } else {
                stretches.append(ScreenTextStretch(start: sample.time, end: sample.time, lines: sample.lines))
                activeKey = key
            }
        }
        return stretches
    }

    private static func wordKey(for lines: [String]) -> [String] {
        let joined = lines.joined(separator: " ")
        let words = joined
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
        if !words.isEmpty { return words }
        let fallback = joined
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return fallback.isEmpty ? [] : [fallback]
    }
}
