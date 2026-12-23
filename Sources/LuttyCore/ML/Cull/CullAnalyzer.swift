import Accelerate
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import os
import Vision

/// On-device photo and video quality analyzer for Batch Culling (Plan 51).
///
/// Uses built-in Apple Vision + Accelerate frameworks (zero downloads) with persistent `AnalysisCache`
/// storage and bounded concurrency.
public actor CullAnalyzer {
    public static let featureID = "media.cull"
    public static let featurePrintFeatureID = "media.feature-print"
    public static let analysisLongEdge = 1024
    public static let minimumEmbeddedLongEdge = 640
    public static let videoSamplePositions: [Double] = [0.10, 0.30, 0.50, 0.70, 0.90]
    private static let cacheWriteBatchSize = 32

    private let cache: AnalysisCache?
    private let maxConcurrency: Int
    private let engine = GradeEngine()

    public init(maxConcurrency: Int = 2) {
        self.cache = AnalysisCache.shared
        self.maxConcurrency = max(1, min(maxConcurrency, 4))
    }

    package init(cache: AnalysisCache?, maxConcurrency: Int = 2) {
        self.cache = cache
        self.maxConcurrency = max(1, min(maxConcurrency, 4))
    }

    /// Resolves the effective `InputProfile` for a media URL before cache lookup and decoding.
    ///
    /// For videos, always inspects container camera-log tags (`CameraLogTags.shared.inspect`) first so
    /// container-tagged Apple Log clips are detected even before the viewer opens them.
    public static func resolvedInputProfile(for url: URL, inherited: InputProfile?) async -> InputProfile {
        let standardized = url.standardizedFileURL
        if MediaFormats.isVideo(standardized) {
            await PreviewMedia.CameraLogTags.shared.inspect(standardized)
        }
        return PreviewMedia.defaultInput(for: standardized, inherited: inherited)
    }

    /// Analyzes a single still or video file, reusing `AnalysisCache` unless `force` is true.
    ///
    /// Per-item decoding or Vision errors return a `CullAnalysis.failed(...)` result rather than throwing,
    /// while task cancellation propagates as `CancellationError`.
    public func analyze(
        _ url: URL,
        force: Bool = false,
        inputProfile: InputProfile? = nil
    ) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        let resolvedInput = await Self.resolvedInputProfile(for: standardized, inherited: inputProfile)
        try Task.checkCancellation()
        let fingerprint = SourceFingerprint(standardized)
        let key = fingerprint.flatMap { Self.cacheKey(for: $0, inputProfile: resolvedInput) }
        let featurePrintKey = fingerprint.flatMap { Self.featurePrintCacheKey(for: $0, inputProfile: resolvedInput) }

        let generation: String?
        if !force, let cache, let key {
            var fetchKeys = [key]
            if let featurePrintKey { fetchKeys.append(featurePrintKey) }
            if let snapshot = try? cache.get(fetchKeys) {
                generation = snapshot.generation
                if let data = snapshot.hits[key],
                   let cached = try? JSONDecoder().decode(CullAnalysis.self, from: data),
                   cached.version == CullAnalysis.currentVersion,
                   !cached.analysisFailed {
                    if cached.featurePrintData != nil {
                        return cached
                    }
                    if let featurePrintKey, let fpData = snapshot.hits[featurePrintKey] {
                        return cached.withFeaturePrintData(fpData)
                    }
                }
            } else {
                generation = try? cache.generation()
            }
        } else {
            generation = try? cache?.generation()
        }

        try Task.checkCancellation()
        let analysis = try await Self.computeAnalysis(
            for: standardized,
            inputProfile: resolvedInput,
            engine: engine
        )
        try Task.checkCancellation()

        if !analysis.analysisFailed,
           let cache, let key, let generation,
           SourceFingerprint(standardized) == fingerprint {
            let encoder = JSONEncoder()
            var entries: [(key: AnalysisCacheKey, payload: Data)] = []
            if let featurePrintKey, let fpData = analysis.featurePrintData {
                if let payload = try? encoder.encode(analysis.withFeaturePrintData(nil)) {
                    entries.append((key, payload))
                    entries.append((featurePrintKey, fpData))
                }
            } else if let payload = try? encoder.encode(analysis) {
                entries.append((key, payload))
            }
            if !entries.isEmpty {
                try? cache.put(entries, generation: generation)
            }
        }
        return analysis
    }

    /// Returns the subset of `urls` that do not currently have a valid cached cull analysis
    /// (and matching feature print when applicable), using a single lock-free `AnalysisCache` read
    /// with zero image/video decoding.
    public func uncachedURLs(
        _ urls: [URL],
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)? = nil
    ) async throws -> [URL] {
        try Task.checkCancellation()
        guard !urls.isEmpty else { return [] }
        guard let cache else { return urls }

        var resolvedInputs: [URL: InputProfile] = [:]
        resolvedInputs.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            let inherited = inputProfileForURL?(url)
            resolvedInputs[url] = await Self.resolvedInputProfile(for: url, inherited: inherited)
        }

        typealias CacheLookup = (
            key: AnalysisCacheKey,
            featurePrintKey: AnalysisCacheKey?
        )
        var lookups: [URL: CacheLookup] = [:]
        lookups.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            let standardized = url.standardizedFileURL
            let profile = resolvedInputs[url] ?? .display
            if let fp = SourceFingerprint(standardized),
               let key = Self.cacheKey(for: fp, inputProfile: profile) {
                let fpKey = Self.featurePrintCacheKey(for: fp, inputProfile: profile)
                lookups[url] = (key, fpKey)
            }
        }
        guard !lookups.isEmpty else { return urls }

        var keysToFetch: [AnalysisCacheKey] = []
        keysToFetch.reserveCapacity(lookups.count * 2)
        for lookup in lookups.values {
            keysToFetch.append(lookup.key)
            if let fpKey = lookup.featurePrintKey {
                keysToFetch.append(fpKey)
            }
        }
        guard let snapshot = try? cache.get(keysToFetch, touchLRU: false) else {
            return urls
        }

        let decoder = JSONDecoder()
        var uncached: [URL] = []
        uncached.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            guard let lookup = lookups[url],
                  let data = snapshot.hits[lookup.key],
                  let cached = try? decoder.decode(CullAnalysis.self, from: data),
                  cached.version == CullAnalysis.currentVersion,
                  !cached.analysisFailed else {
                uncached.append(url)
                continue
            }
            let hasFeaturePrint: Bool
            if let fpKey = lookup.featurePrintKey {
                hasFeaturePrint = cached.featurePrintData != nil || snapshot.hits[fpKey] != nil
            } else {
                hasFeaturePrint = cached.featurePrintData != nil
            }
            if !hasFeaturePrint {
                uncached.append(url)
            }
        }
        return uncached
    }

    /// Analyzes a batch of media URLs with bounded concurrency (default max 2 workers).
    ///
    /// Cache hits are resolved in one lock-free SQLite read transaction before launching workers,
    /// and completed misses are persisted in 32-entry chunks via `AnalysisCache.put(_:generation:)`.
    /// Per-item failures yield `CullAnalysis.failed(...)` and never stall the remaining items.
    public func analyzeBatch(
        _ urls: [URL],
        force: Bool = false,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)? = nil,
        onProgress: (@Sendable (Int, Int, URL, CullAnalysis) -> Void)? = nil
    ) async throws -> [URL: CullAnalysis] {
        try Task.checkCancellation()
        guard !urls.isEmpty else { return [:] }

        let total = urls.count
        var results: [URL: CullAnalysis] = [:]
        results.reserveCapacity(total)

        // Resolve each URL's effective InputProfile before cache lookup so reads, writes, and decode agree.
        var resolvedInputs: [URL: InputProfile] = [:]
        resolvedInputs.reserveCapacity(total)
        for url in urls {
            try Task.checkCancellation()
            let inherited = inputProfileForURL?(url)
            resolvedInputs[url] = await Self.resolvedInputProfile(for: url, inherited: inherited)
        }

        let lookups = try cacheLookups(for: urls, resolvedInputs: resolvedInputs)
        let stored = try force ? nil : storedAnalyses(for: urls, lookups: lookups)
        let generation = stored?.generation ?? (try? cache?.generation())
        var completed = 0
        if let stored {
            for url in urls {
                guard let hit = stored.hits[url] else { continue }
                results[url] = hit
                completed += 1
                onProgress?(completed, total, url, hit)
            }
        }

        let misses = urls.filter { results[$0] == nil }
        guard !misses.isEmpty else { return results }

        let workerLimit = min(maxConcurrency, misses.count)
        let engineHandle = engine
        let cacheHandle = cache
        let cacheGeneration = generation

        try await withThrowingTaskGroup(of: (URL, CullAnalysis).self) { group in
            var nextIndex = 0
            var pendingWrites: [PendingCacheWrite] = []
            pendingWrites.reserveCapacity(Self.cacheWriteBatchSize)

            func enqueueNext() {
                guard nextIndex < misses.count else { return }
                let target = misses[nextIndex]
                nextIndex += 1
                let resolvedInput = resolvedInputs[target] ?? .display
                group.addTask {
                    try Task.checkCancellation()
                    let analysis = try await Self.computeAnalysis(
                        for: target.standardizedFileURL,
                        inputProfile: resolvedInput,
                        engine: engineHandle
                    )
                    try Task.checkCancellation()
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
                if !analysis.analysisFailed,
                   let lookup = lookups[url],
                   let cacheHandle,
                   let cacheGeneration {
                    pendingWrites.append(PendingCacheWrite(
                        url: url, lookup: lookup, analysis: analysis, generation: cacheGeneration
                    ))
                    if pendingWrites.count >= Self.cacheWriteBatchSize {
                        Self.flushBatchWrites(pendingWrites, to: cacheHandle)
                        pendingWrites.removeAll(keepingCapacity: true)
                    }
                }
                enqueueNext()
            }

            if !pendingWrites.isEmpty, let cacheHandle {
                Self.flushBatchWrites(pendingWrites, to: cacheHandle)
            }
        }

        return results
    }

    /// The analyses already stored for `urls`, read in one go. Decodes no media; files without an entry are absent.
    public func cachedAnalyses(
        for urls: [URL],
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)? = nil
    ) async throws -> [URL: CullAnalysis] {
        guard cache != nil, !urls.isEmpty else { return [:] }
        var resolvedInputs: [URL: InputProfile] = [:]
        resolvedInputs.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            resolvedInputs[url] = await Self.resolvedInputProfile(for: url, inherited: inputProfileForURL?(url))
        }
        let lookups = try cacheLookups(for: urls, resolvedInputs: resolvedInputs)
        return try storedAnalyses(for: urls, lookups: lookups)?.hits ?? [:]
    }

    /// What `analyzeStream` should do next.
    public enum StreamStep: Sendable {
        case analyze(URL, inputProfile: InputProfile?)
        /// Nothing to hand out for now, such as while the run is paused.
        case wait
        case finished
    }

    /// Analyses the files `next` hands out, at most `maxConcurrency` at a time, and passes each result to `receive`
    /// as it completes. A slow file holds up only its own worker.
    ///
    /// `next(false)` must answer at once. When it answers `.wait` and nothing is running, results are stored and
    /// `next(true)` is called, which may suspend until there is something to do.
    public func analyzeStream(
        next: @Sendable (_ mayWait: Bool) async -> StreamStep,
        receive: @Sendable (URL, CullAnalysis) async -> Void
    ) async throws {
        let cache = self.cache
        let engine = self.engine
        let limit = maxConcurrency

        try await withThrowingTaskGroup(of: StreamedAnalysis.self) { group in
            var writes: [PendingCacheWrite] = []
            var lastWrite = ContinuousClock.now

            func store() {
                if let cache { Self.flushBatchWrites(writes, to: cache) }
                writes.removeAll(keepingCapacity: true)
                lastWrite = .now
            }

            do {
                var running = 0
                var finished = false
                while true {
                    filling: while !finished, running < limit {
                        var step = await next(false)
                        if case .wait = step {
                            if running > 0 { break filling }
                            store()
                            step = await next(true)
                        }
                        try Task.checkCancellation()
                        switch step {
                        case .analyze(let url, let inputProfile):
                            running += 1
                            group.addTask {
                                try await Self.analyzeStreamed(
                                    url, inputProfile: inputProfile, cache: cache, engine: engine
                                )
                            }
                        case .wait:
                            continue filling
                        case .finished:
                            finished = true
                        }
                    }
                    guard let result = try await group.next() else { break }
                    running -= 1
                    if let write = result.write { writes.append(write) }
                    try Task.checkCancellation()
                    await receive(result.url, result.analysis)
                    if writes.count >= Self.cacheWriteBatchSize || ContinuousClock.now - lastWrite >= .seconds(2) {
                        store()
                    }
                }
            } catch {
                // Writing is skipped in a cancelled task, and these results are finished work.
                if let cache, !writes.isEmpty {
                    let finished = writes
                    await Task.detached { Self.flushBatchWrites(finished, to: cache) }.value
                }
                throw error
            }
            store()
        }
    }

    private struct StreamedAnalysis: Sendable {
        let url: URL
        let analysis: CullAnalysis
        let write: PendingCacheWrite?
    }

    private static func analyzeStreamed(
        _ url: URL, inputProfile: InputProfile?, cache: AnalysisCache?, engine: GradeEngine
    ) async throws -> StreamedAnalysis {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        let resolvedInput = await resolvedInputProfile(for: url, inherited: inputProfile)
        try Task.checkCancellation()
        let lookup = cache == nil ? nil : cacheLookup(for: url, inputProfile: resolvedInput)

        // Read before decoding, so clearing the cache meanwhile discards the write.
        var generation: String?
        if let cache, let lookup {
            if let snapshot = try? cache.get(lookup.keys) {
                generation = snapshot.generation
                if let hit = storedAnalysis(for: lookup, in: snapshot.hits, decoder: JSONDecoder()) {
                    return StreamedAnalysis(url: url, analysis: hit, write: nil)
                }
            } else {
                generation = try? cache.generation()
            }
        }

        let analysis = try await computeAnalysis(for: standardized, inputProfile: resolvedInput, engine: engine)
        try Task.checkCancellation()
        var write: PendingCacheWrite?
        if !analysis.analysisFailed, let lookup, let generation {
            write = PendingCacheWrite(url: url, lookup: lookup, analysis: analysis, generation: generation)
        }
        return StreamedAnalysis(url: url, analysis: analysis, write: write)
    }

    private struct CacheLookup: Sendable {
        let fingerprint: SourceFingerprint
        let key: AnalysisCacheKey
        let featurePrintKey: AnalysisCacheKey?

        var keys: [AnalysisCacheKey] { [key] + (featurePrintKey.map { [$0] } ?? []) }
    }

    private static func cacheLookup(for url: URL, inputProfile: InputProfile) -> CacheLookup? {
        guard let fingerprint = SourceFingerprint(url.standardizedFileURL),
              let key = cacheKey(for: fingerprint, inputProfile: inputProfile) else { return nil }
        return CacheLookup(
            fingerprint: fingerprint,
            key: key,
            featurePrintKey: featurePrintCacheKey(for: fingerprint, inputProfile: inputProfile)
        )
    }

    private func cacheLookups(
        for urls: [URL], resolvedInputs: [URL: InputProfile]
    ) throws -> [URL: CacheLookup] {
        guard cache != nil else { return [:] }
        var lookups: [URL: CacheLookup] = [:]
        lookups.reserveCapacity(urls.count)
        for url in urls {
            try Task.checkCancellation()
            lookups[url] = Self.cacheLookup(for: url, inputProfile: resolvedInputs[url] ?? .display)
        }
        return lookups
    }

    /// Valid stored analyses and the cache generation they were read at, or nil when the cache could not be read.
    private func storedAnalyses(
        for urls: [URL], lookups: [URL: CacheLookup]
    ) throws -> (hits: [URL: CullAnalysis], generation: String)? {
        guard let cache, !lookups.isEmpty,
              let snapshot = try? cache.get(lookups.values.flatMap(\.keys)) else { return nil }
        let decoder = JSONDecoder()
        var hits: [URL: CullAnalysis] = [:]
        hits.reserveCapacity(urls.count)
        for url in urls where hits[url] == nil {
            try Task.checkCancellation()
            guard let lookup = lookups[url] else { continue }
            hits[url] = Self.storedAnalysis(for: lookup, in: snapshot.hits, decoder: decoder)
        }
        return (hits, snapshot.generation)
    }

    private static func storedAnalysis(
        for lookup: CacheLookup, in payloads: [AnalysisCacheKey: Data], decoder: JSONDecoder
    ) -> CullAnalysis? {
        guard let data = payloads[lookup.key],
              let decoded = try? decoder.decode(CullAnalysis.self, from: data),
              decoded.version == CullAnalysis.currentVersion,
              !decoded.analysisFailed else { return nil }
        if decoded.featurePrintData != nil { return decoded }
        guard let featurePrintKey = lookup.featurePrintKey, let data = payloads[featurePrintKey] else { return nil }
        return decoded.withFeaturePrintData(data)
    }

    private struct PendingCacheWrite: Sendable {
        let url: URL
        let lookup: CacheLookup
        let analysis: CullAnalysis
        let generation: String
    }

    private static func flushBatchWrites(
        _ batch: [PendingCacheWrite],
        to cache: AnalysisCache
    ) {
        guard !batch.isEmpty, !Task.isCancelled else { return }
        let encoder = JSONEncoder()
        var entriesByGeneration: [String: [(key: AnalysisCacheKey, payload: Data)]] = [:]
        for item in batch {
            guard !Task.isCancelled,
                  SourceFingerprint(item.url.standardizedFileURL) == item.lookup.fingerprint else {
                continue
            }
            if let fpKey = item.lookup.featurePrintKey, let fpData = item.analysis.featurePrintData {
                guard let cullPayload = try? encoder.encode(item.analysis.withFeaturePrintData(nil)) else {
                    continue
                }
                entriesByGeneration[item.generation, default: []].append((item.lookup.key, cullPayload))
                entriesByGeneration[item.generation, default: []].append((fpKey, fpData))
            } else if let cullPayload = try? encoder.encode(item.analysis) {
                entriesByGeneration[item.generation, default: []].append((item.lookup.key, cullPayload))
            }
        }
        for (generation, entries) in entriesByGeneration {
            try? cache.put(entries, generation: generation)
        }
    }

    /// Maximum side length (in native pixels) decoded by `nativeROISharpness` for bounded 1:1 burst tie-breaks.
    public static let maxNativeROISide = 512

    /// Analyzes a single in-memory `CGImage` directly (useful for testing and direct frame scoring).
    public static func analyzeImage(_ cgImage: CGImage, captureDate: Date? = nil) throws -> CullAnalysis {
        try analyzeImage(cgImage, captureDate: captureDate, useAesthetics: true)
    }

    /// Analyzes an encoded picture that is not a file of its own, such as the preview a camera sends of a photo on its
    /// card. `photo` is the photo itself when it can be read, for where the camera focused.
    public static func analyzePreview(_ encoded: Data, of photo: URL? = nil, captureDate: Date? = nil) async throws -> CullAnalysis {
        var focus: CGRect?
        if let photo { focus = await CullFocus.region(in: photo) }
        try Task.checkCancellation()
        return try autoreleasepool {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: analysisLongEdge]
            guard let source = CGImageSourceCreateWithData(encoded as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw LuttyError.message("This picture cannot be read.")
            }
            return CullFocus.scoring(try analyzeCGImageSync(image, captureDate: captureDate, useAesthetics: true), of: image, at: focus)
        }
    }

    /// Analyzes a single in-memory `CGImage` with optional Vision aesthetics toggle (for testing macOS 14 fallback).
    package static func analyzeImage(
        _ cgImage: CGImage,
        captureDate: Date? = nil,
        useAesthetics: Bool
    ) throws -> CullAnalysis {
        try Task.checkCancellation()
        return try autoreleasepool {
            try analyzeCGImageSync(cgImage, captureDate: captureDate, useAesthetics: useAesthetics)
        }
    }

    /// Returns the preferred normalized ROI (Vision bottom-left coords) for a 1:1 native-resolution tie-break crop:
    /// where the camera focused when that was not on a face, the primary face's upper-face / eye band when a prominent
    /// face is present, or `nil` for a center crop.
    public static func preferredSharpnessROI(for analysis: CullAnalysis) -> CGRect? {
        if let focus = CullFocus.comparisonRegion(for: analysis) { return focus }
        guard let primary = CullScoring.primaryFaces(in: analysis.faces).first,
              primary.boundingBox.height >= CullScoring.primaryFaceMinHeightForBlur else {
            return nil
        }
        let box = primary.boundingBox
        return CGRect(
            x: max(0, min(1, box.minX + box.width * 0.10)),
            y: max(0, min(1, box.minY + box.height * 0.45)),
            width: max(0.01, min(1, box.width * 0.80)),
            height: max(0.01, min(1, box.height * 0.40))
        )
    }

    /// Decodes only a bounded native-resolution 1:1 ROI crop (capped at `512×512` native pixels) around the eye/subject
    /// and evaluates the noise-compensated focus metric at native sensor resolution for burst tie-breaking.
    ///
    /// - Parameters:
    ///   - url: Local image file URL (JPEG, PNG, HEIC, TIFF, or Camera RAW).
    ///   - roiNormalized: Optional target region in Vision normalized bottom-left coordinates (`[0, 1] × [0, 1]`).
    ///     When `nil`, decodes a centered crop capped at `512×512` native pixels.
    /// - Returns: Noise-compensated sharpness score in `[0, 1]`, or `nil` if the file cannot be decoded.
    public static func nativeROISharpness(for url: URL, roiNormalized: CGRect? = nil) -> Float? {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else { return nil }
        return autoreleasepool {
            guard let cropImage = decodeNativeROICrop(from: standardized, roiNormalized: roiNormalized) else {
                return nil
            }
            let useTopDecile = (roiNormalized == nil) || max(cropImage.width, cropImage.height) > 128
            return try? computeNoiseCompensatedSharpnessOnly(cgImage: cropImage, useTopDecile: useTopDecile)
        }
    }

    /// Evaluates bounded 1:1 native-ROI sharpness for a small set of close burst tie-break candidates.
    public static func tieBreakNativeSharpness(
        for urls: [URL],
        analyses: [URL: CullAnalysis]
    ) -> [URL: Float] {
        var scores: [URL: Float] = [:]
        scores.reserveCapacity(urls.count)
        for url in urls {
            let roi = analyses[url].flatMap(preferredSharpnessROI(for:))
            if let score = nativeROISharpness(for: url, roiNormalized: roi) {
                scores[url] = score
            }
        }
        return scores
    }

    private static let rawFileExtensions: Set<String> = [
        "arw", "dng", "cr2", "cr3", "nef", "raf", "orf", "rw2", "pef", "srw", "sr2", "srf", "rwl", "3fr", "iiq",
    ]
    private static let nativeCropContext = CIContext(options: [.workingColorSpace: GradeEngine.sRGB, .cacheIntermediates: false])

    private static func decodeNativeROICrop(from url: URL, roiNormalized: CGRect?) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        let isRaw = rawFileExtensions.contains(ext)

        if let image = CullFocus.fullSizeImage(in: url) {
            let extent = image.extent.integral
            let cropRect = nativeCropRectBottomLeft(fullExtent: extent, roiNormalized: roiNormalized, maxSide: CGFloat(maxNativeROISide))
            return nativeCropContext.createCGImage(image, from: cropRect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }

        if isRaw, let rawFilter = CIRAWFilter(imageURL: url) {
            rawFilter.scaleFactor = 1.0
            guard let output = rawFilter.outputImage else { return nil }
            let extent = output.extent.integral
            guard extent.width >= 4, extent.height >= 4 else { return nil }
            let cropRect = nativeCropRectBottomLeft(
                fullExtent: extent,
                roiNormalized: roiNormalized,
                maxSide: CGFloat(maxNativeROISide)
            )
            return nativeCropContext.createCGImage(output.cropped(to: cropRect), from: cropRect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let fullImage = CGImageSourceCreateImageAtIndex(source, index, decodeOptions as CFDictionary),
              fullImage.width >= 4, fullImage.height >= 4 else {
            return nil
        }

        if orientation == 1 {
            let cropTopDown = nativeCropRectTopDown(
                fullWidth: CGFloat(fullImage.width),
                fullHeight: CGFloat(fullImage.height),
                roiNormalized: roiNormalized,
                maxSide: CGFloat(maxNativeROISide)
            )
            return fullImage.cropping(to: cropTopDown)
        }

        let oriented = CIImage(cgImage: fullImage).oriented(forExifOrientation: orientation)
        let extent = oriented.extent.integral
        guard extent.width >= 4, extent.height >= 4 else { return nil }
        let cropRect = nativeCropRectBottomLeft(
            fullExtent: extent,
            roiNormalized: roiNormalized,
            maxSide: CGFloat(maxNativeROISide)
        )
        return nativeCropContext.createCGImage(oriented.cropped(to: cropRect), from: cropRect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

    private static func nativeCropRectBottomLeft(
        fullExtent: CGRect,
        roiNormalized: CGRect?,
        maxSide: CGFloat
    ) -> CGRect {
        let fullW = fullExtent.width
        let fullH = fullExtent.height
        let cropW: CGFloat
        let cropH: CGFloat
        let centerX: CGFloat
        let centerY: CGFloat

        if let roi = roiNormalized, roi.width > 0, roi.height > 0 {
            let clampedX0 = max(0, min(1, roi.minX))
            let clampedY0 = max(0, min(1, roi.minY))
            let clampedX1 = max(clampedX0, min(1, roi.maxX))
            let clampedY1 = max(clampedY0, min(1, roi.maxY))
            let rw = clampedX1 - clampedX0
            let rh = clampedY1 - clampedY0
            cropW = min(fullW, min(maxSide, max(64, rw * fullW)))
            cropH = min(fullH, min(maxSide, max(64, rh * fullH)))
            centerX = fullExtent.minX + (clampedX0 + rw * 0.5) * fullW
            centerY = fullExtent.minY + (clampedY0 + rh * 0.5) * fullH
        } else {
            cropW = min(fullW, maxSide)
            cropH = min(fullH, maxSide)
            centerX = fullExtent.midX
            centerY = fullExtent.midY
        }

        let minX = max(fullExtent.minX, min(fullExtent.maxX - cropW, floor(centerX - cropW * 0.5)))
        let minY = max(fullExtent.minY, min(fullExtent.maxY - cropH, floor(centerY - cropH * 0.5)))
        return CGRect(x: minX, y: minY, width: floor(cropW), height: floor(cropH)).intersection(fullExtent)
    }

    private static func nativeCropRectTopDown(
        fullWidth: CGFloat,
        fullHeight: CGFloat,
        roiNormalized: CGRect?,
        maxSide: CGFloat
    ) -> CGRect {
        let bl = nativeCropRectBottomLeft(
            fullExtent: CGRect(x: 0, y: 0, width: fullWidth, height: fullHeight),
            roiNormalized: roiNormalized,
            maxSide: maxSide
        )
        let topY = max(0, min(fullHeight - bl.height, fullHeight - bl.maxY))
        return CGRect(x: bl.minX, y: topY, width: bl.width, height: bl.height)
    }

    // MARK: - Cache Key

    private struct CacheParameters: Encodable {
        let longEdge: Int
        let minimumEmbeddedLongEdge: Int
        let videoSamplePositions: [Double]
        let inputProfile: String
        let featurePrintRevision: Int
        let faceRectanglesRevision: Int
        let faceQualityRevision: Int
        let faceLandmarksRevision: Int
        let aestheticsAvailable: Bool
        let scoringSchemaVersion: Int
    }

    private struct FeaturePrintCacheParameters: Encodable {
        let longEdge: Int
        let minimumEmbeddedLongEdge: Int
        let videoSamplePositions: [Double]
        let inputProfile: String
        let featurePrintRevision: Int
        let format: String
    }

    private static let modelVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let aes = CullScoring.isAestheticsAvailable ? 1 : 0
        return "macOS-\(os.majorVersion).\(os.minorVersion)-fp2-fr3-fcq3-fl3-aes\(aes)"
    }()

    private static let featurePrintModelVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS-\(os.majorVersion).\(os.minorVersion)-fp2"
    }()

    package static func cacheKey(
        for fingerprint: SourceFingerprint,
        inputProfile: InputProfile = .display
    ) -> AnalysisCacheKey? {
        let params = CacheParameters(
            longEdge: analysisLongEdge,
            minimumEmbeddedLongEdge: minimumEmbeddedLongEdge,
            videoSamplePositions: videoSamplePositions,
            inputProfile: inputProfile.rawValue,
            featurePrintRevision: VNGenerateImageFeaturePrintRequestRevision2,
            faceRectanglesRevision: VNDetectFaceRectanglesRequestRevision3,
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

    /// Shared `media.feature-print` cache key storing raw `"LFP1"` `Float32` embeddings reusable across features.
    package static func featurePrintCacheKey(
        for fingerprint: SourceFingerprint,
        inputProfile: InputProfile = .display
    ) -> AnalysisCacheKey? {
        let params = FeaturePrintCacheParameters(
            longEdge: analysisLongEdge,
            minimumEmbeddedLongEdge: minimumEmbeddedLongEdge,
            videoSamplePositions: videoSamplePositions,
            inputProfile: inputProfile.rawValue,
            featurePrintRevision: VNGenerateImageFeaturePrintRequestRevision2,
            format: "LFP1"
        )
        return try? AnalysisCacheKey(
            source: fingerprint,
            featureID: featurePrintFeatureID,
            modelID: "apple-vision-feature-print",
            modelVersion: featurePrintModelVersion,
            parameters: params,
            schemaVersion: 2
        )
    }

    // MARK: - Media Analysis

    private static func computeAnalysis(
        for url: URL,
        inputProfile: InputProfile,
        engine: GradeEngine
    ) async throws -> CullAnalysis {
        try Task.checkCancellation()
        // The metadata read overlaps the decode.
        async let captureDate = resolveCaptureDate(for: url)

        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failed(captureDate: await captureDate, reason: "File not found.")
        }

        do {
            if MediaFormats.isVideo(url) {
                let analysis = try await analyzeVideo(url, inputProfile: inputProfile, engine: engine)
                return analysis.withCaptureDate(await captureDate)
            } else if MediaFormats.isStill(url) {
                let analysis = try await analyzeStill(url, engine: engine)
                return analysis.withCaptureDate(await captureDate)
            } else {
                return .failed(captureDate: await captureDate, reason: "Unsupported media format.")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed(captureDate: await captureDate, reason: error.localizedDescription)
        }
    }

    private static func resolveCaptureDate(for url: URL) async -> Date? {
        guard let metadata = try? await MediaMetadataReader.read(url) else { return nil }
        return metadata.captureDate
    }

    // MARK: - Still Decoding

    private static func analyzeStill(
        _ url: URL,
        engine: GradeEngine
    ) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let poster = try await PreviewMedia.poster(from: url, longEdge: analysisLongEdge)
        let focusRegion = await CullFocus.region(in: url)
        try Task.checkCancellation()

        return try autoreleasepool {
            let image: CGImage
            let posterExtent = poster.image.extent
            let posterLongEdge = max(posterExtent.width, posterExtent.height)

            if posterLongEdge < CGFloat(minimumEmbeddedLongEdge),
               let fallback = decodeFallbackStill(url, existingLongEdge: posterLongEdge, context: engine.context) {
                image = fallback
            } else if let rendered = renderToSRGBCGImage(poster.image, context: engine.context) {
                image = rendered
            } else {
                throw LuttyError.message("Could not render preview image for \(url.lastPathComponent).")
            }

            try Task.checkCancellation()
            return CullFocus.scoring(try analyzeCGImageSync(image, captureDate: nil), of: image, at: focusRegion)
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
        inputProfile: InputProfile,
        engine: GradeEngine
    ) async throws -> CullAnalysis {
        try Task.checkCancellation()
        let timeline = try await VideoFrameTimeline.load(from: url)
        let durationSeconds = timeline.duration
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            throw LuttyError.message("Video duration is unavailable for \(url.lastPathComponent).")
        }

        let isLog = inputProfile.isLog
        let isHDRToneMapped = inputProfile.hdrTransferOverride != nil
            || (inputProfile == .display && timeline.hasHDRTransfer)

        var logGrade = Grade()
        if isLog {
            logGrade.input = inputProfile
            logGrade.rendering = .standard
            logGrade.autoMode = .off
        }
        let sampleGrade = logGrade

        let maxSampleSeconds = max(0, durationSeconds - 1.0 / max(timeline.fps, 1.0))

        var frameAnalyses: [CullAnalysis] = []
        frameAnalyses.reserveCapacity(videoSamplePositions.count)

        // Decode and render the next sample while this one is analysed.
        let positions = OSAllocatedUnfairLock(initialState: videoSamplePositions[...])
        try await withOrderedPrefetch(depth: 1) { () -> CGImage? in
            while let fraction = positions.withLock({ $0.popFirst() }) {
                try Task.checkCancellation()
                let sampleSeconds = min(max(0, durationSeconds * fraction), maxSampleSeconds)
                guard let previewFrame = try? await timeline.frame(
                    at: sampleSeconds,
                    input: inputProfile,
                    longEdge: analysisLongEdge
                ) else {
                    continue
                }
                try Task.checkCancellation()
                let displayImage: CGImage? = autoreleasepool {
                    let scaled = PreviewMedia.scaled(previewFrame.image, longEdge: analysisLongEdge)
                    let outputCI: CIImage
                    if isLog {
                        outputCI = engine.render(scaled, with: sampleGrade, includeText: false)
                    } else {
                        // For .display, .hlg, and .pq, VideoFrameTimeline / GradeEngine.videoFrame
                        // already applies canonical Rec.709 decode or HDRTransform.working BT.2408 shoulder.
                        outputCI = scaled
                    }
                    return renderToSRGBCGImage(outputCI, context: engine.context)
                }
                if let displayImage { return displayImage }
            }
            return nil
        } consume: { displayImage in
            try Task.checkCancellation()
            let frameResult: CullAnalysis? = autoreleasepool {
                try? analyzeCGImageSync(displayImage, captureDate: nil, isHDRToneMapped: isHDRToneMapped)
            }
            if let frameResult {
                frameAnalyses.append(frameResult)
            }
        }

        guard !frameAnalyses.isEmpty else {
            throw LuttyError.message("Could not extract any frames from \(url.lastPathComponent).")
        }

        return aggregateVideoFrames(frameAnalyses)
    }

    private static func aggregateVideoFrames(_ frames: [CullAnalysis]) -> CullAnalysis {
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

        let anyChannelValues = top.compactMap(\.anyChannelClippedHighlights)
        let avgAnyChannelClipped: Float? = anyChannelValues.isEmpty
            ? nil
            : anyChannelValues.reduce(0, +) / Float(anyChannelValues.count)

        let achromaticValues = top.compactMap(\.achromaticClippedHighlights)
        let avgAchromaticClipped: Float? = achromaticValues.isEmpty
            ? nil
            : achromaticValues.reduce(0, +) / Float(achromaticValues.count)

        let faceLumaValues = top.compactMap(\.faceMedianLuminance)
        let avgFaceLuma: Float? = faceLumaValues.isEmpty
            ? nil
            : faceLumaValues.reduce(0, +) / Float(faceLumaValues.count)

        let faceClippedValues = top.compactMap(\.faceClippedHighlights)
        let avgFaceClipped: Float? = faceClippedValues.isEmpty
            ? nil
            : faceClippedValues.reduce(0, +) / Float(faceClippedValues.count)

        let primaryFaceHeight = best.faces.max(by: { $0.area < $1.area })?.boundingBox.height
        let exposure = CullScoring.evaluateExposure(
            clippedHighlights: avgClipped,
            crushedShadows: avgCrushed,
            meanLuminance: avgMean,
            anyChannelClippedHighlights: avgAnyChannelClipped,
            achromaticClippedHighlights: avgAchromaticClipped,
            primaryFaceHeight: primaryFaceHeight,
            faceMedianLuminance: avgFaceLuma,
            faceClippedHighlights: avgFaceClipped
        )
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
            faces: best.faces,
            isBlurry: blurry,
            isOverexposed: exposure.isOverexposed,
            isUnderexposed: exposure.isUnderexposed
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
            captureDate: nil,
            analysisFailed: false,
            failureReason: nil,
            anyChannelClippedHighlights: avgAnyChannelClipped,
            achromaticClippedHighlights: avgAchromaticClipped,
            faceMedianLuminance: avgFaceLuma,
            faceClippedHighlights: avgFaceClipped
        )
    }

    // MARK: - Single-Image Vision + vImage Pipeline

    private struct DetectedFaceEntry {
        let face: CullFace
        let leftEyePoints: [CGPoint]?
        let rightEyePoints: [CGPoint]?
    }

    private struct PixelRect {
        let xRange: Range<Int>
        let yRange: Range<Int>
    }

    private struct VisionMeasurements {
        let featurePrintData: Data?
        let aestheticsScore: Float?
        let isUtility: Bool?
        let faceEntries: [DetectedFaceEntry]
    }

    private static func measureWithVision(_ cgImage: CGImage, useAesthetics: Bool) throws -> VisionMeasurements {
        let width = cgImage.width
        let height = cgImage.height

        // 1. Batched core Vision requests sharing one image pyramid.
        // Run VNDetectFaceRectanglesRequest (Rev 3) first so yaw & pitch are reliably populated.
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let featurePrintRequest = VNGenerateImageFeaturePrintRequest()
        featurePrintRequest.revision = VNGenerateImageFeaturePrintRequestRevision2

        let faceRectanglesRequest = VNDetectFaceRectanglesRequest()
        faceRectanglesRequest.revision = VNDetectFaceRectanglesRequestRevision3

        try handler.perform([featurePrintRequest, faceRectanglesRequest])

        var featurePrintData: Data?
        if let observation = featurePrintRequest.results?.first as? VNFeaturePrintObservation {
            featurePrintData = CullGrouper.encodeFeaturePrint(observation: observation)
        }

        // Run macOS 15+ aesthetics in its own perform call so any failure falls back
        // to the technical quality formula instead of failing the whole item.
        var aestheticsScore: Float?
        var isUtility: Bool?
        if useAesthetics {
            if #available(macOS 15.0, *) {
                let aestheticsRequest = VNCalculateImageAestheticsScoresRequest()
                if (try? handler.perform([aestheticsRequest])) != nil,
                   let observation = aestheticsRequest.results?.first as? VNImageAestheticsScoresObservation {
                    if observation.overallScore.isFinite {
                        aestheticsScore = max(-1, min(1, observation.overallScore))
                    }
                    isUtility = observation.isUtility
                }
            }
        }

        // 2. Face capture quality (Rev 3) and 76-point landmarks (Rev 3) only when faces were found,
        // passing detected face observations so yaw, pitch, quality, and landmarks stay matched by UUID.
        let detectedFaces = faceRectanglesRequest.results ?? []
        let faceEntries: [DetectedFaceEntry]
        if !detectedFaces.isEmpty {
            let faceQualityRequest = VNDetectFaceCaptureQualityRequest()
            faceQualityRequest.revision = VNDetectFaceCaptureQualityRequestRevision3
            faceQualityRequest.inputFaceObservations = detectedFaces

            let landmarksRequest = VNDetectFaceLandmarksRequest()
            landmarksRequest.revision = VNDetectFaceLandmarksRequestRevision3
            landmarksRequest.constellation = .constellation76Points
            landmarksRequest.inputFaceObservations = detectedFaces

            try? handler.perform([faceQualityRequest, landmarksRequest])

            let qualityResults = faceQualityRequest.results ?? []
            let qualityByUUID = Dictionary(
                qualityResults.map { ($0.uuid, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let landmarkResults = landmarksRequest.results ?? []
            let landmarksByUUID = Dictionary(
                landmarkResults.map { ($0.uuid, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let imageSize = CGSize(width: width, height: height)

            faceEntries = detectedFaces.enumerated().map { index, face in
                let matchedQuality = qualityByUUID[face.uuid]
                    ?? (index < qualityResults.count ? qualityResults[index] : nil)
                let matchedLandmarks = landmarksByUUID[face.uuid]
                    ?? (index < landmarkResults.count ? landmarkResults[index] : nil)

                let rawYaw = face.yaw ?? matchedQuality?.yaw ?? matchedLandmarks?.yaw
                let rawPitch = face.pitch ?? matchedQuality?.pitch ?? matchedLandmarks?.pitch
                let yawDegrees = rawYaw.map { Float($0.doubleValue * 180.0 / .pi) }
                let pitchDegrees = rawPitch.map { Float($0.doubleValue * 180.0 / .pi) }

                let leftRegion = matchedLandmarks?.landmarks?.leftEye
                let rightRegion = matchedLandmarks?.landmarks?.rightEye
                let leftPoints = leftRegion?.pointsInImage(imageSize: imageSize)
                let rightPoints = rightRegion?.pointsInImage(imageSize: imageSize)
                let leftPrecisions = leftRegion?.precisionEstimatesPerPoint
                let rightPrecisions = rightRegion?.precisionEstimatesPerPoint

                let eyeEval = CullScoring.evaluateEyesClosed(
                    boundingBox: face.boundingBox,
                    yawDegrees: yawDegrees,
                    pitchDegrees: pitchDegrees,
                    leftEyePoints: leftPoints,
                    rightEyePoints: rightPoints,
                    leftEyePrecisions: leftPrecisions,
                    rightEyePrecisions: rightPrecisions
                )
                let cullFace = CullFace(
                    boundingBox: face.boundingBox,
                    captureQuality: matchedQuality?.faceCaptureQuality ?? face.faceCaptureQuality,
                    leftEyeEAR: eyeEval.leftEAR,
                    rightEyeEAR: eyeEval.rightEAR,
                    eyesClosed: eyeEval.eyesClosed,
                    yawDegrees: yawDegrees,
                    pitchDegrees: pitchDegrees
                )
                return DetectedFaceEntry(
                    face: cullFace,
                    leftEyePoints: leftPoints,
                    rightEyePoints: rightPoints
                )
            }
        } else {
            faceEntries = []
        }

        return VisionMeasurements(
            featurePrintData: featurePrintData,
            aestheticsScore: aestheticsScore,
            isUtility: isUtility,
            faceEntries: faceEntries
        )
    }

    private static func analyzeCGImageSync(
        _ cgImage: CGImage,
        captureDate: Date?,
        useAesthetics: Bool = true,
        isHDRToneMapped: Bool = false
    ) throws -> CullAnalysis {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Image has empty dimensions.")
        }

        // Vision and the whole-image pixel statistics don't depend on each other.
        nonisolated(unsafe) var vision: Result<VisionMeasurements, any Error>?
        nonisolated(unsafe) var pixels: Result<ImageMetrics, any Error>?
        DispatchQueue.concurrentPerform(iterations: 2) { part in
            autoreleasepool {
                if part == 0 {
                    vision = Result { try measureWithVision(cgImage, useAesthetics: useAesthetics) }
                } else {
                    pixels = Result { try computeImageMetrics(cgImage: cgImage, isHDRToneMapped: isHDRToneMapped) }
                }
            }
        }
        let measured = try vision!.get()
        let imageMetrics = try pixels!.get()
        let featurePrintData = measured.featurePrintData
        let aestheticsScore = measured.aestheticsScore
        var isUtility = measured.isUtility
        let faceEntries = measured.faceEntries

        let faces = faceEntries.map(\.face)

        // Identify primary faces (top-2 by area with height >= 50% of largest) for eye-landmark sharpness ROIs.
        let sortedEntries = faceEntries.sorted { lhs, rhs in
            if lhs.face.area != rhs.face.area { return lhs.face.area > rhs.face.area }
            return lhs.face.boundingBox.minX < rhs.face.boundingBox.minX
        }
        let primaryEntry = sortedEntries.first
        let primaryFaceEntries: [DetectedFaceEntry]
        if let largest = primaryEntry {
            let minHeight = largest.face.boundingBox.height * 0.5
            primaryFaceEntries = sortedEntries.prefix(2).filter { $0.face.boundingBox.height >= minHeight }
        } else {
            primaryFaceEntries = []
        }

        // 3. Accelerate vImage noise-compensated sharpness, per-channel clipping, and face-ROI exposure metrics.
        let pixelMetrics = computePixelMetrics(
            image: imageMetrics,
            primaryFaceBox: primaryEntry?.face.boundingBox,
            primaryFaceEntries: primaryFaceEntries,
            isHDRToneMapped: isHDRToneMapped
        )

        // On macOS 14 / fallback when Vision aesthetics is unavailable, populate utility signal via lightweight heuristic.
        if aestheticsScore == nil, isUtility == nil {
            isUtility = pixelMetrics.heuristicUtility
        }

        let frameSharpness = pixelMetrics.frameSharpness
        let faceSharpness = pixelMetrics.faceSharpness
        let sharpnessScore: Float = if let faceSharpness {
            CullScoring.clamp01(0.70 * faceSharpness + 0.30 * frameSharpness)
        } else {
            frameSharpness
        }

        let primaryFaceHeight = primaryEntry?.face.boundingBox.height
        let exposure = CullScoring.evaluateExposure(
            clippedHighlights: pixelMetrics.clippedHighlights,
            crushedShadows: pixelMetrics.crushedShadows,
            meanLuminance: pixelMetrics.meanLuminance,
            anyChannelClippedHighlights: pixelMetrics.anyChannelClippedHighlights,
            achromaticClippedHighlights: pixelMetrics.achromaticClippedHighlights,
            primaryFaceHeight: primaryFaceHeight,
            faceMedianLuminance: pixelMetrics.faceMedianLuminance,
            faceClippedHighlights: pixelMetrics.faceClippedHighlights
        )
        let blurry = CullScoring.isBlurry(
            sharpnessScore: sharpnessScore,
            faceSharpnessScore: faceSharpness,
            primaryFaceHeight: primaryFaceHeight
        )
        let composite = CullScoring.compositeScore(
            aestheticsScore: aestheticsScore,
            isUtility: isUtility,
            sharpnessNorm: sharpnessScore,
            exposureNorm: exposure.exposureNorm,
            faces: faces,
            isBlurry: blurry,
            isOverexposed: exposure.isOverexposed,
            isUnderexposed: exposure.isUnderexposed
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
            failureReason: nil,
            anyChannelClippedHighlights: pixelMetrics.anyChannelClippedHighlights,
            achromaticClippedHighlights: pixelMetrics.achromaticClippedHighlights,
            faceMedianLuminance: pixelMetrics.faceMedianLuminance,
            faceClippedHighlights: pixelMetrics.faceClippedHighlights
        )
    }

    // MARK: - Accelerate vImage Sharpness & Exposure

    private struct PixelMetrics {
        let frameSharpness: Float
        let faceSharpness: Float?
        let clippedHighlights: Float
        let anyChannelClippedHighlights: Float
        let achromaticClippedHighlights: Float
        let crushedShadows: Float
        let meanLuminance: Float
        let faceMedianLuminance: Float?
        let faceClippedHighlights: Float?
        let heuristicUtility: Bool
    }

    private struct RasterBuffers {
        let width: Int
        let height: Int
        var argbBytes: [UInt8]
        var lumaBytes: [UInt8]
        var histogram: [vImagePixelCount]
    }

    private static func rasterizeToSRGBAndLuma(cgImage: CGImage) throws -> RasterBuffers {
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

        return RasterBuffers(
            width: width,
            height: height,
            argbBytes: argbBytes,
            lumaBytes: lumaBytes,
            histogram: histogram
        )
    }

    private struct SharpnessBuffers {
        let smoothed: [Float]
        let lapSmoothed: [Float]
        let immerkaer: [Float]
    }

    private static func computeSharpnessBuffers(lumaBytes: inout [UInt8], width: Int, height: Int) throws -> SharpnessBuffers {
        let pixelCount = width * height
        var lumaFloat = [Float](repeating: 0, count: pixelCount)
        var smoothed = [Float](repeating: 0, count: pixelCount)
        var lapSmoothed = [Float](repeating: 0, count: pixelCount)
        var immerkaer = [Float](repeating: 0, count: pixelCount)

        // 3x3 binomial low-pass kernel (reduces white-noise Laplacian variance by 49x while preserving optical edges).
        var binomialKernel: [Float] = [
            1.0 / 16.0, 2.0 / 16.0, 1.0 / 16.0,
            2.0 / 16.0, 4.0 / 16.0, 2.0 / 16.0,
            1.0 / 16.0, 2.0 / 16.0, 1.0 / 16.0,
        ]
        var laplacianKernel: [Float] = [
            0,  1, 0,
            1, -4, 1,
            0,  1, 0,
        ]
        // Immerkaer (1996) 3x3 noise estimation kernel (zero response on flat regions and straight H/V edges).
        var immerkaerKernel: [Float] = [
             1, -2,  1,
            -2,  4, -2,
             1, -2,  1,
        ]

        let floatRowBytes = width * MemoryLayout<Float>.stride
        let convError: vImage_Error = lumaBytes.withUnsafeMutableBytes { srcRaw in
            lumaFloat.withUnsafeMutableBytes { floatRaw in
                smoothed.withUnsafeMutableBytes { smoothRaw in
                    lapSmoothed.withUnsafeMutableBytes { lapRaw in
                        immerkaer.withUnsafeMutableBytes { immRaw in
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
                            var smoothBuf = vImage_Buffer(
                                data: smoothRaw.baseAddress!,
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
                            var immBuf = vImage_Buffer(
                                data: immRaw.baseAddress!,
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
                            let errSmooth = vImageConvolve_PlanarF(
                                &srcF,
                                &smoothBuf,
                                nil,
                                0,
                                0,
                                &binomialKernel,
                                3,
                                3,
                                0,
                                vImage_Flags(kvImageEdgeExtend)
                            )
                            guard errSmooth == kvImageNoError else { return errSmooth }
                            let errLap = vImageConvolve_PlanarF(
                                &smoothBuf,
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
                            return vImageConvolve_PlanarF(
                                &srcF,
                                &immBuf,
                                nil,
                                0,
                                0,
                                &immerkaerKernel,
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

        return SharpnessBuffers(smoothed: smoothed, lapSmoothed: lapSmoothed, immerkaer: immerkaer)
    }

    static func computeNoiseCompensatedSharpnessOnly(
        cgImage: CGImage,
        useTopDecile: Bool
    ) throws -> Float {
        var raster = try rasterizeToSRGBAndLuma(cgImage: cgImage)
        let width = raster.width
        let height = raster.height
        guard width > 2, height > 2 else { return 0 }

        let buffers = try computeSharpnessBuffers(lumaBytes: &raster.lumaBytes, width: width, height: height)
        let insetX = width > 4 ? 2..<(width - 2) : 1..<(width - 1)
        let insetY = height > 4 ? 2..<(height - 2) : 1..<(height - 1)
        let noiseSigma = estimateImmerkaerNoiseSigma(
            immerkaer: buffers.immerkaer,
            lumaBytes: raster.lumaBytes,
            width: width,
            xRange: insetX,
            yRange: insetY
        )

        if useTopDecile {
            let stats = evaluateTiledSharpnessAndEdges(
                smoothed: buffers.smoothed,
                lapSmoothed: buffers.lapSmoothed,
                width: width,
                xRange: insetX,
                yRange: insetY,
                noiseSigma: noiseSigma,
                topFraction: 0.15
            )
            return stats.frameSharpness
        }

        return regionSharpness(
            smoothed: buffers.smoothed,
            lapSmoothed: buffers.lapSmoothed,
            width: width,
            rois: [PixelRect(xRange: insetX, yRange: insetY)],
            noiseSigma: noiseSigma
        )
    }

    /// Pixel statistics that don't depend on the faces found.
    private struct ImageMetrics {
        let raster: RasterBuffers
        let clippedHighlights: Float
        let anyChannelClippedHighlights: Float
        let achromaticClippedHighlights: Float
        let crushedShadows: Float
        let meanLuminance: Float
        let dominantBinFraction: Float
        let dominantBinLuminance: Float
        /// Nil when the image is too small to measure.
        let sharpness: (buffers: SharpnessBuffers, noiseSigma: Float, tiled: TiledSharpnessResult)?
    }

    /// The level at which any one channel counts as clipped. See `computeImageMetrics` for tone-mapped HDR.
    private static func clipThreshold(isHDRToneMapped: Bool) -> UInt8 { isHDRToneMapped ? 255 : 253 }

    /// The interior the 3×3 kernels measure without touching the image edge.
    private static func sharpnessInsets(width: Int, height: Int) -> (x: Range<Int>, y: Range<Int>) {
        (width > 4 ? 2..<(width - 2) : 1..<(width - 1), height > 4 ? 2..<(height - 2) : 1..<(height - 1))
    }

    private static func computeImageMetrics(cgImage: CGImage, isHDRToneMapped: Bool) throws -> ImageMetrics {
        var raster = try rasterizeToSRGBAndLuma(cgImage: cgImage)
        let width = raster.width
        let height = raster.height
        let pixelCount = width * height
        let total = Double(pixelCount)

        // Per-channel RGB highlight clipping & shadow crush directly from XRGB8888 buffer.
        // For BT.2408 HDR-tonemapped frames (HLG/PQ), 700-950 nit speculars compress into 252-254
        // below the 1000-nit peak, so only full-scale 255 counts as clipped.
        let anyChannelClipThreshold = clipThreshold(isHDRToneMapped: isHDRToneMapped)
        let achromaticClipThreshold: UInt8 = isHDRToneMapped ? 255 : 252
        var anyChannelClippedCount = 0
        var achromaticClippedCount = 0
        var crushedCount = 0
        raster.argbBytes.withUnsafeBufferPointer { ptr in
            var idx = 0
            let byteCount = pixelCount * 4
            while idx < byteCount {
                let r = ptr[idx + 1]
                let g = ptr[idx + 2]
                let b = ptr[idx + 3]
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                if maxC >= anyChannelClipThreshold { anyChannelClippedCount += 1 }
                if minC >= achromaticClipThreshold { achromaticClippedCount += 1 }
                if maxC <= 3 { crushedCount += 1 }
                idx += 4
            }
        }

        let anyChannelClipped = Float(Double(anyChannelClippedCount) / total)
        let achromaticClipped = Float(Double(achromaticClippedCount) / total)
        let clippedHighlights = max(anyChannelClipped, achromaticClipped)
        let crushedShadows = Float(Double(crushedCount) / total)

        var weightedSum: Double = 0
        var modeBin = 0
        var modeCount: vImagePixelCount = 0
        for bin in 0..<256 {
            let count = raster.histogram[bin]
            weightedSum += Double(bin) * Double(count)
            if count > modeCount {
                modeCount = count
                modeBin = bin
            }
        }
        let meanLuminance = Float(weightedSum / (255.0 * total))

        // Dominant flat-histogram bin concentration (±2 bins around mode) for macOS 14 utility heuristic.
        var modeBandCount: vImagePixelCount = 0
        for bin in max(0, modeBin - 2)...min(255, modeBin + 2) {
            modeBandCount += raster.histogram[bin]
        }
        let dominantBinFraction = Float(Double(modeBandCount) / total)
        let dominantBinLuminance = Float(modeBin) / 255.0

        var sharpness: (buffers: SharpnessBuffers, noiseSigma: Float, tiled: TiledSharpnessResult)?
        if width > 2, height > 2 {
            // Noise-compensated sharpness convolutions on luminance.
            let buffers = try computeSharpnessBuffers(lumaBytes: &raster.lumaBytes, width: width, height: height)
            let insets = sharpnessInsets(width: width, height: height)

            let noiseSigma = estimateImmerkaerNoiseSigma(
                immerkaer: buffers.immerkaer,
                lumaBytes: raster.lumaBytes,
                width: width,
                xRange: insets.x,
                yRange: insets.y
            )

            let tiled = evaluateTiledSharpnessAndEdges(
                smoothed: buffers.smoothed,
                lapSmoothed: buffers.lapSmoothed,
                width: width,
                xRange: insets.x,
                yRange: insets.y,
                noiseSigma: noiseSigma,
                topFraction: 0.12
            )
            sharpness = (buffers, noiseSigma, tiled)
        }

        return ImageMetrics(
            raster: raster,
            clippedHighlights: clippedHighlights,
            anyChannelClippedHighlights: anyChannelClipped,
            achromaticClippedHighlights: achromaticClipped,
            crushedShadows: crushedShadows,
            meanLuminance: meanLuminance,
            dominantBinFraction: dominantBinFraction,
            dominantBinLuminance: dominantBinLuminance,
            sharpness: sharpness
        )
    }

    private static func computePixelMetrics(
        image: ImageMetrics,
        primaryFaceBox: CGRect?,
        primaryFaceEntries: [DetectedFaceEntry],
        isHDRToneMapped: Bool
    ) -> PixelMetrics {
        let raster = image.raster
        let width = raster.width
        let height = raster.height
        let anyChannelClipThreshold = clipThreshold(isHDRToneMapped: isHDRToneMapped)

        // Primary face-ROI exposure (median luma & any-channel highlight clipping).
        var faceMedianLuminance: Float?
        var faceClippedHighlights: Float?
        if let faceBox = primaryFaceBox, faceBox.height >= CullScoring.primaryFaceMinHeightForBlur {
            let rawX0 = max(0, Int(floor(faceBox.minX * CGFloat(width))))
            let rawX1 = min(width, Int(ceil(faceBox.maxX * CGFloat(width))))
            let rawY0 = max(0, Int(floor((1.0 - faceBox.maxY) * CGFloat(height))))
            let rawY1 = min(height, Int(ceil((1.0 - faceBox.minY) * CGFloat(height))))
            let rawW = rawX1 - rawX0
            let rawH = rawY1 - rawY0
            // Slight 10% inset when face is large enough so background corners outside the face oval don't bias face exposure.
            let padX = rawW >= 20 ? rawW / 10 : 0
            let padY = rawH >= 20 ? rawH / 10 : 0
            let fx0 = rawX0 + padX
            let fx1 = rawX1 - padX
            let fy0 = rawY0 + padY
            let fy1 = rawY1 - padY
            let facePixels = max(0, fx1 - fx0) * max(0, fy1 - fy0)
            if facePixels >= 16 {
                var faceHist = [Int](repeating: 0, count: 256)
                var faceClippedCount = 0
                raster.argbBytes.withUnsafeBufferPointer { argb in
                    raster.lumaBytes.withUnsafeBufferPointer { luma in
                        for y in fy0..<fy1 {
                            let rowPixelStart = y * width
                            for x in fx0..<fx1 {
                                let pIdx = rowPixelStart + x
                                faceHist[Int(luma[pIdx])] += 1
                                let bIdx = pIdx * 4
                                let maxC = max(argb[bIdx + 1], max(argb[bIdx + 2], argb[bIdx + 3]))
                                if maxC >= anyChannelClipThreshold {
                                    faceClippedCount += 1
                                }
                            }
                        }
                    }
                }
                let medianTarget = (facePixels + 1) / 2
                var cumulative = 0
                var medianBin = 0
                for bin in 0..<256 {
                    cumulative += faceHist[bin]
                    if cumulative >= medianTarget {
                        medianBin = bin
                        break
                    }
                }
                faceMedianLuminance = Float(medianBin) / 255.0
                faceClippedHighlights = Float(faceClippedCount) / Float(facePixels)
            }
        }

        guard let sharpness = image.sharpness else {
            return PixelMetrics(
                frameSharpness: 0,
                faceSharpness: nil,
                clippedHighlights: image.clippedHighlights,
                anyChannelClippedHighlights: image.anyChannelClippedHighlights,
                achromaticClippedHighlights: image.achromaticClippedHighlights,
                crushedShadows: image.crushedShadows,
                meanLuminance: image.meanLuminance,
                faceMedianLuminance: faceMedianLuminance,
                faceClippedHighlights: faceClippedHighlights,
                heuristicUtility: false
            )
        }

        let buffers = sharpness.buffers
        let tiled = sharpness.tiled
        let insets = sharpnessInsets(width: width, height: height)
        let eyeROIs = buildEyeSharpnessROIs(
            primaryFaceEntries: primaryFaceEntries,
            imageWidth: width,
            imageHeight: height,
            insetX: insets.x,
            insetY: insets.y
        )
        let faceSharpness: Float? = eyeROIs.isEmpty
            ? nil
            : regionSharpness(
                smoothed: buffers.smoothed,
                lapSmoothed: buffers.lapSmoothed,
                width: width,
                rois: eyeROIs,
                noiseSigma: sharpness.noiseSigma
            )

        let heuristicUtility = CullScoring.evaluateUtilityHeuristic(
            dominantBinFraction: image.dominantBinFraction,
            dominantBinLuminance: image.dominantBinLuminance,
            strongEdgeFraction: tiled.strongEdgeFraction,
            axisAlignedEdgeRatio: tiled.axisAlignedEdgeRatio,
            hasFaces: primaryFaceBox != nil
        )

        return PixelMetrics(
            frameSharpness: tiled.frameSharpness,
            faceSharpness: faceSharpness,
            clippedHighlights: image.clippedHighlights,
            anyChannelClippedHighlights: image.anyChannelClippedHighlights,
            achromaticClippedHighlights: image.achromaticClippedHighlights,
            crushedShadows: image.crushedShadows,
            meanLuminance: image.meanLuminance,
            faceMedianLuminance: faceMedianLuminance,
            faceClippedHighlights: faceClippedHighlights,
            heuristicUtility: heuristicUtility
        )
    }

    /// Estimates i.i.d. pixel noise standard deviation `σ̂_n` (0...255 scale) using Immerkaer's 3×3 kernel.
    /// Computes per-tile median `|N * I|` (ignoring clamped black/white pixels) across an adaptive up-to-8×8 grid
    /// and takes the 25th percentile across valid tiles so sharp subjects or edges do not inflate the noise floor.
    private static func estimateImmerkaerNoiseSigma(
        immerkaer: [Float],
        lumaBytes: [UInt8],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Float {
        let spanX = xRange.upperBound - xRange.lowerBound
        let spanY = yRange.upperBound - yRange.lowerBound
        guard spanX >= 4, spanY >= 4 else { return 0 }

        let gridCols = max(1, min(8, spanX / 16))
        let gridRows = max(1, min(8, spanY / 16))
        var tileSigmas: [Float] = []
        tileSigmas.reserveCapacity(gridCols * gridRows)

        // Quantize |N * I| in 0.5-unit bins up to 255.5 (512 bins -> zero per-tile sorting allocations).
        let binCount = 512
        var hist = [Int](repeating: 0, count: binCount)
        // For N(0, (6*sigma)^2), median(|Z|) = 6 * 0.67448975 * sigma = 4.0469385 * sigma.
        let medianToSigma: Float = 1.0 / 4.0469385

        immerkaer.withUnsafeBufferPointer { immPtr in
            lumaBytes.withUnsafeBufferPointer { lumaPtr in
                for tr in 0..<gridRows {
                    let ty0 = yRange.lowerBound + (tr * spanY) / gridRows
                    let ty1 = yRange.lowerBound + ((tr + 1) * spanY) / gridRows
                    for tc in 0..<gridCols {
                        let tx0 = xRange.lowerBound + (tc * spanX) / gridCols
                        let tx1 = xRange.lowerBound + ((tc + 1) * spanX) / gridCols
                        for i in 0..<binCount { hist[i] = 0 }
                        var validCount = 0
                        for y in ty0..<ty1 {
                            let rowStart = y * width
                            for x in tx0..<tx1 {
                                let idx = rowStart + x
                                let luma = lumaPtr[idx]
                                guard luma > 2, luma < 253 else { continue }
                                let mag = abs(immPtr[idx])
                                let bin = min(binCount - 1, Int(mag * 2.0))
                                hist[bin] += 1
                                validCount += 1
                            }
                        }
                        guard validCount >= 16 else { continue }
                        let target = (validCount + 1) / 2
                        var cumulative = 0
                        var medianBin = 0
                        for b in 0..<binCount {
                            cumulative += hist[b]
                            if cumulative >= target {
                                medianBin = b
                                break
                            }
                        }
                        let medianVal: Float = medianBin == 0 ? 0 : (Float(medianBin) + 0.5) * 0.5
                        tileSigmas.append(medianVal * medianToSigma)
                    }
                }
            }
        }

        guard !tileSigmas.isEmpty else { return 0 }
        tileSigmas.sort()
        return tileSigmas[tileSigmas.count / 4]
    }

    private struct TiledSharpnessResult {
        let frameSharpness: Float
        let strongEdgeFraction: Float
        let axisAlignedEdgeRatio: Float
    }

    private struct TileEnergy {
        let index: Int
        let meanLapSq: Float
        let meanGradSq: Float
        let cleanGradVar: Float
    }

    /// Evaluates noise-compensated sharpness over an adaptive up-to-8×8 tile grid, aggregating the top-decile
    /// highest-gradient active tiles so shallow-DOF bokeh backgrounds never dilute sharp subjects, while also
    /// collecting axis-aligned edge statistics for the macOS 14 utility/screenshot heuristic.
    private static func evaluateTiledSharpnessAndEdges(
        smoothed: [Float],
        lapSmoothed: [Float],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>,
        noiseSigma: Float,
        topFraction: Double
    ) -> TiledSharpnessResult {
        let spanX = xRange.upperBound - xRange.lowerBound
        let spanY = yRange.upperBound - yRange.lowerBound
        guard spanX > 0, spanY > 0 else {
            return TiledSharpnessResult(frameSharpness: 0, strongEdgeFraction: 0, axisAlignedEdgeRatio: 0)
        }

        let gridCols = max(1, min(8, spanX / 16))
        let gridRows = max(1, min(8, spanY / 16))
        let gradNoiseFloor = CullScoring.smoothedGradientNoiseSafety
            * CullScoring.smoothedGradientNoiseGain * noiseSigma * noiseSigma

        var tiles: [TileEnergy] = []
        tiles.reserveCapacity(gridCols * gridRows)
        var totalPixels = 0
        var strongEdgeCount = 0
        var axisAlignedEdgeCount = 0

        smoothed.withUnsafeBufferPointer { smoothPtr in
            lapSmoothed.withUnsafeBufferPointer { lapPtr in
                var tileIndex = 0
                for tr in 0..<gridRows {
                    let ty0 = yRange.lowerBound + (tr * spanY) / gridRows
                    let ty1 = yRange.lowerBound + ((tr + 1) * spanY) / gridRows
                    for tc in 0..<gridCols {
                        let tx0 = xRange.lowerBound + (tc * spanX) / gridCols
                        let tx1 = xRange.lowerBound + ((tc + 1) * spanX) / gridCols
                        let count = (tx1 - tx0) * (ty1 - ty0)
                        guard count > 0 else {
                            tileIndex += 1
                            continue
                        }

                        var lapSqSum: Double = 0
                        var gradSqSum: Double = 0
                        for y in ty0..<ty1 {
                            let rowStart = y * width
                            for x in tx0..<tx1 {
                                let idx = rowStart + x
                                let l = Double(lapPtr[idx])
                                lapSqSum += l * l
                                let gx = 0.5 * Double(smoothPtr[idx + 1] - smoothPtr[idx - 1])
                                let gy = 0.5 * Double(smoothPtr[idx + width] - smoothPtr[idx - width])
                                gradSqSum += gx * gx + gy * gy

                                let agx = abs(gx)
                                let agy = abs(gy)
                                if agx + agy >= 18.0 {
                                    strongEdgeCount += 1
                                    let hi = max(agx, agy)
                                    let lo = min(agx, agy)
                                    if lo <= 0.30 * hi {
                                        axisAlignedEdgeCount += 1
                                    }
                                }
                            }
                        }

                        let n = Double(count)
                        let meanLapSq = Float(lapSqSum / n)
                        let meanGradSq = Float(gradSqSum / n)
                        let cleanGradVar = max(0, meanGradSq - gradNoiseFloor)
                        tiles.append(TileEnergy(
                            index: tileIndex,
                            meanLapSq: meanLapSq,
                            meanGradSq: meanGradSq,
                            cleanGradVar: cleanGradVar
                        ))
                        totalPixels += count
                        tileIndex += 1
                    }
                }
            }
        }

        let strongEdgeFraction = totalPixels > 0 ? Float(strongEdgeCount) / Float(totalPixels) : 0
        let axisAlignedEdgeRatio = strongEdgeCount > 0 ? Float(axisAlignedEdgeCount) / Float(strongEdgeCount) : 0

        guard !tiles.isEmpty else {
            return TiledSharpnessResult(
                frameSharpness: 0,
                strongEdgeFraction: strongEdgeFraction,
                axisAlignedEdgeRatio: axisAlignedEdgeRatio
            )
        }

        // Select top-decile tiles by mid-band gradient activity (independent of high-frequency noise spikes).
        tiles.sort { lhs, rhs in
            if lhs.cleanGradVar != rhs.cleanGradVar { return lhs.cleanGradVar > rhs.cleanGradVar }
            return lhs.index < rhs.index
        }
        let topCount = max(1, Int(ceil(Double(tiles.count) * topFraction)))
        let selected = tiles.prefix(topCount)
        let denom = Float(selected.count)
        let pooledLapSq = selected.reduce(Float(0)) { $0 + $1.meanLapSq } / denom
        let pooledGradSq = selected.reduce(Float(0)) { $0 + $1.meanGradSq } / denom

        let frameSharpness = CullScoring.noiseCompensatedSharpness(
            smoothedLaplacianMeanSq: pooledLapSq,
            smoothedGradientMeanSq: pooledGradSq,
            noiseSigma: noiseSigma
        )
        return TiledSharpnessResult(
            frameSharpness: frameSharpness,
            strongEdgeFraction: strongEdgeFraction,
            axisAlignedEdgeRatio: axisAlignedEdgeRatio
        )
    }

    /// Builds dilated top-down pixel ROIs around Vision `leftEye` / `rightEye` landmark contours for primary face(s),
    /// falling back to the upper-face band only when eye landmarks are absent on a face.
    private static func buildEyeSharpnessROIs(
        primaryFaceEntries: [DetectedFaceEntry],
        imageWidth: Int,
        imageHeight: Int,
        insetX: Range<Int>,
        insetY: Range<Int>
    ) -> [PixelRect] {
        var rois: [PixelRect] = []
        rois.reserveCapacity(primaryFaceEntries.count * 2)

        func dilatedEyeRect(from points: [CGPoint]?) -> PixelRect? {
            guard let points, points.count >= 2 else { return nil }
            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = -CGFloat.greatestFiniteMagnitude
            for pt in points {
                guard pt.x.isFinite, pt.y.isFinite else { continue }
                let px = pt.x
                let pyTop = CGFloat(imageHeight) - pt.y
                minX = min(minX, px)
                maxX = max(maxX, px)
                minY = min(minY, pyTop)
                maxY = max(maxY, pyTop)
            }
            guard minX <= maxX, minY <= maxY else { return nil }
            let eyeW = max(1, maxX - minX)
            let eyeH = max(1, maxY - minY)
            let padX = max(4.0, eyeW * 0.45)
            let padY = max(4.0, max(eyeH * 0.90, eyeW * 0.35))
            let x0 = max(insetX.lowerBound, Int(floor(minX - padX)))
            let x1 = min(insetX.upperBound, Int(ceil(maxX + padX)))
            let y0 = max(insetY.lowerBound, Int(floor(minY - padY)))
            let y1 = min(insetY.upperBound, Int(ceil(maxY + padY)))
            guard x1 - x0 >= 4, y1 - y0 >= 4 else { return nil }
            return PixelRect(xRange: x0..<x1, yRange: y0..<y1)
        }

        for entry in primaryFaceEntries {
            var addedForFace = false
            if let leftRect = dilatedEyeRect(from: entry.leftEyePoints) {
                rois.append(leftRect)
                addedForFace = true
            }
            if let rightRect = dilatedEyeRect(from: entry.rightEyePoints) {
                rois.append(rightRect)
                addedForFace = true
            }
            if !addedForFace {
                // Upper-face fallback (normalized Y in [minY + 0.45*h, minY + 0.85*h], X inset 10%).
                let box = entry.face.boundingBox
                let normX0 = box.minX + box.width * 0.10
                let normX1 = box.maxX - box.width * 0.10
                let normY0 = box.minY + box.height * 0.45
                let normY1 = box.minY + box.height * 0.85
                let x0 = max(insetX.lowerBound, Int(floor(normX0 * CGFloat(imageWidth))))
                let x1 = min(insetX.upperBound, Int(ceil(normX1 * CGFloat(imageWidth))))
                let y0 = max(insetY.lowerBound, Int(floor((1.0 - normY1) * CGFloat(imageHeight))))
                let y1 = min(insetY.upperBound, Int(ceil((1.0 - normY0) * CGFloat(imageHeight))))
                if x1 - x0 >= 4, y1 - y0 >= 4 {
                    rois.append(PixelRect(xRange: x0..<x1, yRange: y0..<y1))
                }
            }
        }
        return rois
    }

    private static func regionSharpness(
        smoothed: [Float],
        lapSmoothed: [Float],
        width: Int,
        rois: [PixelRect],
        noiseSigma: Float
    ) -> Float {
        var lapSqSum: Double = 0
        var gradSqSum: Double = 0
        var count = 0

        smoothed.withUnsafeBufferPointer { smoothPtr in
            lapSmoothed.withUnsafeBufferPointer { lapPtr in
                for roi in rois {
                    for y in roi.yRange {
                        let rowStart = y * width
                        for x in roi.xRange {
                            let idx = rowStart + x
                            let l = Double(lapPtr[idx])
                            lapSqSum += l * l
                            let gx = 0.5 * Double(smoothPtr[idx + 1] - smoothPtr[idx - 1])
                            let gy = 0.5 * Double(smoothPtr[idx + width] - smoothPtr[idx - width])
                            gradSqSum += gx * gx + gy * gy
                            count += 1
                        }
                    }
                }
            }
        }

        guard count > 0 else { return 0 }
        let n = Double(count)
        return CullScoring.noiseCompensatedSharpness(
            smoothedLaplacianMeanSq: Float(lapSqSum / n),
            smoothedGradientMeanSq: Float(gradSqSum / n),
            noiseSigma: noiseSigma
        )
    }
}

package extension CullAnalysis {
    func withFeaturePrintData(_ data: Data?) -> CullAnalysis {
        replacing(featurePrintData: data, captureDate: captureDate)
    }

    fileprivate func withCaptureDate(_ date: Date?) -> CullAnalysis {
        replacing(featurePrintData: featurePrintData, captureDate: date)
    }

    private func replacing(featurePrintData: Data?, captureDate: Date?) -> CullAnalysis {
        CullAnalysis(
            version: version,
            aestheticsScore: aestheticsScore,
            isUtility: isUtility,
            sharpnessScore: sharpnessScore,
            faceSharpnessScore: faceSharpnessScore,
            isBlurry: isBlurry,
            clippedHighlights: clippedHighlights,
            crushedShadows: crushedShadows,
            meanLuminance: meanLuminance,
            isOverexposed: isOverexposed,
            isUnderexposed: isUnderexposed,
            faces: faces,
            compositeScore: compositeScore,
            featurePrintData: featurePrintData,
            captureDate: captureDate,
            analysisFailed: analysisFailed,
            failureReason: failureReason,
            anyChannelClippedHighlights: anyChannelClippedHighlights,
            achromaticClippedHighlights: achromaticClippedHighlights,
            faceMedianLuminance: faceMedianLuminance,
            faceClippedHighlights: faceClippedHighlights,
            focusRegion: focusRegion,
            focusSharpnessScore: focusSharpnessScore
        )
    }
}
