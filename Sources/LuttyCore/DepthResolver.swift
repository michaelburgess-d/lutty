import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Summary returned by `DepthResolver.analyze(...)` for stills and videos (Plan 11 CLI & UI).
public struct DepthAnalysisReport: Sendable {
    public let map: DepthMap
    public let modelID: String
    public let origin: DepthOrigin
    public let framesAnalyzed: Int
    public let shots: [DepthShotSummary]
    public let depthRange: DepthMapStatistics
    public let cacheBytes: Int64
    public let cacheHit: Bool
    public let elapsedMilliseconds: Int

    public init(
        map: DepthMap,
        modelID: String,
        origin: DepthOrigin,
        framesAnalyzed: Int,
        shots: [DepthShotSummary],
        depthRange: DepthMapStatistics,
        cacheBytes: Int64,
        cacheHit: Bool,
        elapsedMilliseconds: Int
    ) {
        self.map = map
        self.modelID = modelID
        self.origin = origin
        self.framesAnalyzed = framesAnalyzed
        self.shots = shots
        self.depthRange = depthRange
        self.cacheBytes = cacheBytes
        self.cacheHit = cacheHit
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// Resolves and caches 16-bit depth maps for both preview and export.
/// Lookup order: memory NSCache (<= 32 MB) -> persistent `AnalysisCache` / `AnalysisArtifactStore`
/// -> Plan 94 ImageIO camera auxiliary disparity/depth -> Depth Anything V2 Small via `AnalysisScheduler`.
/// Identical concurrent requests share one in-flight task.
public actor DepthResolver {
    public static let live = DepthResolver()
    @TaskLocal public static var override: DepthResolver?

    static let analysisLongEdge = 1024
    private static let schemaVersion = 1
    private static let payloadVersion = 1

    private static let analysisContext = CIContext(options: GradeEngine.contextOptions)

    private struct InFlightEntry {
        let id: UUID
        let task: Task<DepthMap, Error>
        var waiters: Int
    }

    private let engine: DepthEngine
    private let imageIOProvider: ImageIODepthProvider
    private let cache: AnalysisCache?
    private let scheduler: AnalysisScheduler
    private let memoryCache: NSCache<NSString, DepthMap>
    private var inFlight: [String: InFlightEntry] = [:]

    package init(
        engine: DepthEngine = .live,
        imageIOProvider: ImageIODepthProvider = ImageIODepthProvider(),
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared
    ) {
        self.engine = engine
        self.imageIOProvider = imageIOProvider
        self.cache = cache
        self.scheduler = scheduler
        let mem = NSCache<NSString, DepthMap>()
        mem.totalCostLimit = 32 * 1024 * 1024
        mem.countLimit = 24
        self.memoryCache = mem
    }

    package init(
        backend: any DepthInferenceBackend,
        imageIOProvider: ImageIODepthProvider = ImageIODepthProvider(),
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared
    ) {
        self.init(
            engine: DepthEngine(backend: backend),
            imageIOProvider: imageIOProvider,
            cache: cache,
            scheduler: scheduler
        )
    }

    /// True when a still file carries an ImageIO auxiliary disparity or depth map (Plan 94).
    public nonisolated func hasCameraAuxiliaryDepth(for source: URL) -> Bool {
        imageIOProvider.hasAuxiliaryDepth(for: source)
    }

    /// Returns true if `grade` requires depth maps for either Picture Depth Effects or any enabled `.depth` Style Layer mask.
    public static func gradeRequiresDepth(_ grade: Grade) -> Bool {
        if grade.picture.hasDepthEffects { return true }
        return grade.styleLayers.contains { layer in
            layer.enabled &&
                layer.mask == .smart &&
                layer.hasActiveContent &&
                PictureAdjustments.clamp(layer.strength, to: 0...1) > 0 &&
                layer.smartMask?.kind == .depth
        }
    }

    /// Resolves and attaches `grade.depthMap` whenever depth effects or a `.depth` mask layer is active.
    /// Zero ML cost and zero cache I/O when depth is inactive.
    public func resolve(_ grade: Grade, source: URL, frameTime: Double? = nil) async throws -> Grade {
        guard Self.gradeRequiresDepth(grade) else { return grade }
        var resolved = grade
        let prepared = try await buildCacheKey(for: source, grade: resolved, frameTime: frameTime)
        if let existing = resolved.depthMap, existing.key == prepared.key.digest {
            if prepared.isVideo && existing.track == nil,
               let track = await cachedTrack(for: source, grade: resolved) {
                resolved.depthMap = DepthMap(
                    key: existing.key,
                    image: existing.image,
                    frameTime: existing.frameTime,
                    modelID: existing.modelID,
                    origin: existing.origin,
                    statistics: existing.statistics,
                    track: track,
                    sourceDuration: prepared.sourceDuration
                )
            }
            return resolved
        }
        let (map, _) = try await depthMapStatus(for: source, grade: resolved, frameTime: frameTime)
        resolved.depthMap = map
        return resolved
    }

    /// Computes or loads a 16-bit depth map for one still or video frame.
    public func depthMap(for source: URL, grade: Grade, frameTime: Double? = nil) async throws -> DepthMap {
        try await depthMapStatus(for: source, grade: grade, frameTime: frameTime).map
    }

    /// Computes or loads a 16-bit depth map and reports whether it was served from memory or disk cache.
    public func depthMapStatus(
        for source: URL,
        grade: Grade,
        frameTime: Double? = nil,
        force: Bool = false
    ) async throws -> (map: DepthMap, cacheHit: Bool) {
        try Task.checkCancellation()
        let prepared = try await buildCacheKey(for: source, grade: grade, frameTime: frameTime)
        let digest = prepared.key.digest

        let trackHandle: DepthTrackHandle? = if prepared.isVideo {
            await cachedTrack(for: source, grade: grade)
        } else {
            nil
        }

        func attachingTrack(_ base: DepthMap) -> DepthMap {
            guard trackHandle != nil || prepared.sourceDuration != nil else { return base }
            if base.track == trackHandle && base.sourceDuration == prepared.sourceDuration {
                return base
            }
            return DepthMap(
                key: base.key,
                image: base.image,
                frameTime: base.frameTime,
                modelID: base.modelID,
                origin: base.origin,
                statistics: base.statistics,
                track: trackHandle,
                sourceDuration: prepared.sourceDuration
            )
        }

        if !force {
            if let memHit = memoryCache.object(forKey: digest as NSString) {
                return (attachingTrack(memHit), true)
            }
            let snapshot = try? cache?.get([prepared.key])
            if let data = snapshot?.hits[prepared.key],
               let decoded = Self.decodePayload(data, key: digest, modelID: prepared.modelID) {
                storeInMemory(decoded)
                return (attachingTrack(decoded), true)
            }
            // If a video already has a stabilized `.ldepth` track covering this frame, decode straight from it.
            if let trackHandle {
                let targetCM = CMTime(seconds: max(0, prepared.frameTime ?? 0), preferredTimescale: 600_000)
                if let frameImg = trackHandle.frame(atSourceTime: targetCM),
                   let pixels = DepthMap.extractGray16(from: frameImg) {
                    let stats = DepthMap.computeStatistics(pixels: pixels, width: frameImg.width, height: frameImg.height)
                    let map = DepthMap(
                        key: digest,
                        image: frameImg,
                        frameTime: prepared.frameTime,
                        modelID: prepared.modelID,
                        origin: .model,
                        statistics: stats,
                        track: trackHandle,
                        sourceDuration: prepared.sourceDuration,
                        pixels: pixels
                    )
                    storeInMemory(map)
                    return (map, true)
                }
            }
        }

        if !force, var existing = inFlight[digest] {
            existing.waiters += 1
            inFlight[digest] = existing
            let map = try await awaitInFlight(digest: digest, entryID: existing.id, task: existing.task)
            return (attachingTrack(map), false)
        }

        let engine = self.engine
        let imageIOProvider = self.imageIOProvider
        let scheduler = self.scheduler
        let preparedKey = prepared.key
        let fallbackMLKey = prepared.mlFallbackKey
        let inputProfile = prepared.input
        let lensCorrection = grade.geometry.rawLensCorrection
        let requestedTime = prepared.frameTime
        let isVideo = prepared.isVideo
        let useCameraAuxiliary = prepared.useCameraAuxiliary
        let fingerprint = prepared.fingerprint

        let task = Task.detached(priority: .userInitiated) { () throws -> DepthMap in
            try Task.checkCancellation()
            if useCameraAuxiliary {
                if let aux = imageIOProvider.depth(source: source, targetSize: nil),
                   let cgImage = DepthMap.makeGray16Image(pixels: aux.pixels, width: aux.width, height: aux.height) {
                    let stats = DepthMap.computeStatistics(pixels: aux.pixels, width: aux.width, height: aux.height)
                    let map = DepthMap(
                        key: digest,
                        image: cgImage,
                        frameTime: nil,
                        modelID: aux.modelID,
                        origin: .cameraAuxiliary,
                        statistics: stats,
                        pixels: aux.pixels
                    )
                    await self.recordComputedMap(map, key: preparedKey, fingerprint: fingerprint, source: source, generation: nil)
                    return map
                }
            }

            // When camera auxiliary depth fails and falls back to ML, construct and persist under the ML AnalysisCacheKey.
            let effectiveKey = useCameraAuxiliary ? (fallbackMLKey ?? preparedKey) : preparedKey
            let effectiveDigest = effectiveKey.digest
            if useCameraAuxiliary, !force,
               let cachedFallback = await self.lookupCachedMap(for: effectiveKey, modelID: engine.modelID) {
                return cachedFallback
            }

            let input = try await Self.analysisInput(
                source: source,
                isVideo: isVideo,
                input: inputProfile,
                lensCorrection: lensCorrection,
                frameTime: requestedTime
            )
            try Task.checkCancellation()

            let request = AnalysisJobRequest(
                cacheKey: effectiveKey,
                title: "Depth Analysis",
                featureID: "depth.map",
                sourceURL: source,
                modelID: engine.modelID,
                weightClass: .heavy,
                priority: .interactive
            )
            let result = try await scheduler.submit(request) { context in
                try await context.checkpoint()
                return try await engine.estimateDepth(input.image)
            }
            guard let cgImage = DepthMap.makeGray16Image(
                pixels: result.pixels,
                width: result.width,
                height: result.height
            ) else {
                throw LuttyError.message("Could not build 16-bit depth image.")
            }
            let guideLuma = Self.extractGuideLuma(from: input.image, width: result.width, height: result.height)
            let stats = DepthMap.computeStatistics(
                pixels: result.pixels,
                width: result.width,
                height: result.height,
                guideLuma: guideLuma
            )
            let map = DepthMap(
                key: effectiveDigest,
                image: cgImage,
                frameTime: input.frameTime,
                modelID: result.modelID,
                origin: result.origin,
                statistics: stats,
                pixels: result.pixels
            )
            await self.recordComputedMap(map, key: effectiveKey, fingerprint: fingerprint, source: source, generation: nil)
            return map
        }

        let entryID = UUID()
        inFlight[digest] = InFlightEntry(id: entryID, task: task, waiters: 1)
        let map = try await awaitInFlight(digest: digest, entryID: entryID, task: task)
        return (attachingTrack(map), false)
    }

    /// Runs full depth analysis for a still or video (`frame`, `shot`, or `clip` scope) and returns a rich report.
    public func analyze(
        source: URL,
        grade: Grade,
        scope: DepthTrackScope = .frame,
        sourceTime: Double? = nil,
        force: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> DepthAnalysisReport {
        try await analyze(
            source: source,
            grade: grade,
            scope: scope,
            sourceTime: sourceTime,
            maximumSourceSeconds: nil,
            force: force,
            onProgress: onProgress
        )
    }

    package func analyze(
        source: URL,
        grade: Grade,
        scope: DepthTrackScope = .frame,
        sourceTime: Double? = nil,
        maximumSourceSeconds: Double?,
        force: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> DepthAnalysisReport {
        let start = ContinuousClock.now
        let isVideo = GradeEngine.isVideo(source)
        if isVideo && (scope == .shot || scope == .clip) {
            let trackResult = try await DepthStabilizer.stabilizeVideo(
                source: source,
                grade: grade,
                scope: scope,
                anchorSourceTime: sourceTime,
                maximumSourceSeconds: maximumSourceSeconds,
                cache: cache,
                scheduler: scheduler,
                depthEngine: engine,
                force: force,
                onProgress: onProgress
            )
            let anchorTime = sourceTime ?? trackResult.handle.records.first?.seconds ?? 0
            let anchorCM = CMTime(seconds: max(0, anchorTime), preferredTimescale: 600_000)
            guard let anchorImg = trackResult.handle.frame(atSourceTime: anchorCM) ?? trackResult.handle.decodeFrame(at: 0) else {
                throw LuttyError.message("Stabilized depth track contains no decodable frames.")
            }
            let info = try? await GradeEngine.videoInfo(source)
            let sourceDuration = info.map { CMTime(seconds: max(0, $0.duration), preferredTimescale: 600_000) }
            let prepared = try await buildCacheKey(for: source, grade: grade, frameTime: anchorTime)
            let map = DepthMap(
                key: prepared.key.digest,
                image: anchorImg,
                frameTime: anchorTime,
                modelID: trackResult.modelID,
                origin: .model,
                statistics: trackResult.depthRange,
                track: trackResult.handle,
                sourceDuration: sourceDuration
            )
            storeInMemory(map)
            return DepthAnalysisReport(
                map: map,
                modelID: trackResult.modelID,
                origin: .model,
                framesAnalyzed: trackResult.framesAnalyzed,
                shots: trackResult.shots,
                depthRange: trackResult.depthRange,
                cacheBytes: trackResult.cacheBytes,
                cacheHit: false,
                elapsedMilliseconds: trackResult.elapsedMilliseconds
            )
        }

        let (map, cacheHit) = try await depthMapStatus(for: source, grade: grade, frameTime: sourceTime, force: force)
        let elapsed = Self.elapsedMillis(since: start)
        let bytes = Int64(map.width * map.height * MemoryLayout<UInt16>.stride)
        let shots: [DepthShotSummary] = map.track?.shots ?? []
        return DepthAnalysisReport(
            map: map,
            modelID: map.modelID,
            origin: map.origin,
            framesAnalyzed: map.track?.frameCount ?? 1,
            shots: shots,
            depthRange: map.statistics,
            cacheBytes: map.track?.byteSize ?? bytes,
            cacheHit: cacheHit,
            elapsedMilliseconds: elapsed
        )
    }

    /// Read-only lookup: returns a cached `DepthMap` (and any cached video track) without triggering ML inference.
    public func cachedDepthMap(for source: URL, grade: Grade, frameTime: Double? = nil) async -> DepthMap? {
        guard let prepared = try? await buildCacheKey(for: source, grade: grade, frameTime: frameTime) else {
            return nil
        }
        let digest = prepared.key.digest
        let track: DepthTrackHandle? = prepared.isVideo ? await cachedTrack(for: source, grade: grade) : nil

        if let memHit = memoryCache.object(forKey: digest as NSString) {
            if let track, memHit.track == nil {
                return DepthMap(
                    key: memHit.key, image: memHit.image, frameTime: memHit.frameTime,
                    modelID: memHit.modelID, origin: memHit.origin, statistics: memHit.statistics,
                    track: track, sourceDuration: prepared.sourceDuration
                )
            }
            return memHit
        }
        if let snapshot = try? cache?.get([prepared.key]),
           let data = snapshot.hits[prepared.key],
           let decoded = Self.decodePayload(data, key: digest, modelID: prepared.modelID) {
            storeInMemory(decoded)
            if let track {
                return DepthMap(
                    key: decoded.key, image: decoded.image, frameTime: decoded.frameTime,
                    modelID: decoded.modelID, origin: decoded.origin, statistics: decoded.statistics,
                    track: track, sourceDuration: prepared.sourceDuration
                )
            }
            return decoded
        }
        if let track {
            let anchorCM = CMTime(seconds: max(0, prepared.frameTime ?? 0), preferredTimescale: 600_000)
            if let img = track.frame(atSourceTime: anchorCM) ?? track.decodeFrame(at: 0),
               let pixels = DepthMap.extractGray16(from: img) {
                let stats = DepthMap.computeStatistics(pixels: pixels, width: img.width, height: img.height)
                return DepthMap(
                    key: digest, image: img, frameTime: prepared.frameTime,
                    modelID: prepared.modelID, origin: .model, statistics: stats,
                    track: track, sourceDuration: prepared.sourceDuration, pixels: pixels
                )
            }
        }
        return nil
    }

    /// Validates whether `map` matches the current `(source, input, rawLensCorrection, frameTime)` cache digest.
    package func matchesCacheKey(
        _ map: DepthMap,
        for source: URL,
        grade: Grade,
        frameTime: Double? = nil
    ) async -> Bool {
        guard let prepared = try? await buildCacheKey(for: source, grade: grade, frameTime: frameTime) else {
            return false
        }
        if map.origin == .cameraAuxiliary {
            return prepared.useCameraAuxiliary && map.key == prepared.key.digest
        }
        let expectedMLDigest = prepared.mlFallbackKey?.digest ?? prepared.key.digest
        if map.key == expectedMLDigest {
            return true
        }
        // For stabilized video tracks, allow reuse if the track itself belongs to the current (source, input, model)
        // and covers the requested frameTime (or frameTime is nil).
        if prepared.isVideo,
           let track = map.track,
           let fingerprint = prepared.fingerprint {
            let modelVersion = await engine.modelVersion()
            if let expectedTrackKey = try? DepthStabilizer.trackCacheKey(
                fingerprint: fingerprint,
                input: prepared.input,
                modelID: engine.modelID,
                modelVersion: modelVersion
            ), track.key == expectedTrackKey.digest {
                if let requested = frameTime {
                    return track.covers(sourceSeconds: requested)
                }
                return true
            }
        }
        return false
    }

    /// Looks up a cached `.ldepth` video track handle for `source` without running inference.
    public func cachedTrack(for source: URL, grade: Grade) async -> DepthTrackHandle? {
        guard GradeEngine.isVideo(source),
              let cache,
              let fingerprint = SourceFingerprint(source) else {
            return nil
        }
        let input = grade.input.supported(for: source)
        let modelVersion = await engine.modelVersion()
        guard let key = try? DepthStabilizer.trackCacheKey(
            fingerprint: fingerprint,
            input: input,
            modelID: engine.modelID,
            modelVersion: modelVersion
        ) else {
            return nil
        }
        return try? DepthTrackStore.open(for: key, cache: cache)
    }

    // MARK: - In-Flight Deduplication & Caching

    private func awaitInFlight(digest: String, entryID: UUID, task: Task<DepthMap, Error>) async throws -> DepthMap {
        let released = OSAllocatedUnfairLock(initialState: false)
        func claimRelease() -> Bool {
            released.withLock { already in
                if already { return false }
                already = true
                return true
            }
        }
        do {
            let map = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                if claimRelease() {
                    Task { await self.releaseWaiter(digest: digest, entryID: entryID) }
                }
            }
            if claimRelease() {
                releaseWaiter(digest: digest, entryID: entryID)
            }
            try Task.checkCancellation()
            return map
        } catch {
            if claimRelease() {
                releaseWaiter(digest: digest, entryID: entryID)
            }
            throw error
        }
    }

    private func releaseWaiter(digest: String, entryID: UUID) {
        guard var entry = inFlight[digest], entry.id == entryID else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlight[digest] = nil
            entry.task.cancel()
        } else {
            inFlight[digest] = entry
        }
    }

    private func storeInMemory(_ map: DepthMap) {
        let cost = map.width * map.height * MemoryLayout<UInt16>.stride
        memoryCache.setObject(map, forKey: map.key as NSString, cost: cost)
    }

    private func lookupCachedMap(for key: AnalysisCacheKey, modelID: String) -> DepthMap? {
        let digest = key.digest
        if let memHit = memoryCache.object(forKey: digest as NSString) {
            return memHit
        }
        if let snapshot = try? cache?.get([key]),
           let data = snapshot.hits[key],
           let decoded = Self.decodePayload(data, key: digest, modelID: modelID) {
            storeInMemory(decoded)
            return decoded
        }
        return nil
    }

    private func recordComputedMap(
        _ map: DepthMap,
        key: AnalysisCacheKey,
        fingerprint: SourceFingerprint?,
        source: URL,
        generation: String?
    ) {
        storeInMemory(map)
        if let cache, let fingerprint, SourceFingerprint(source) == fingerprint,
           let payload = try? Self.encodePayload(map) {
            try? cache.put(payload, for: key, generation: generation)
        }
    }

    // MARK: - Cache Key & Canonical Analysis Input

    private struct CacheParameters: Encodable {
        let frameMilliseconds: Int64?
        let input: String
        let rawLensCorrection: Bool?
        let analysisLongEdge: Int
        let temporalAlgorithmVersion: Int
    }

    private struct PreparedKey {
        let key: AnalysisCacheKey
        let mlFallbackKey: AnalysisCacheKey?
        let fingerprint: SourceFingerprint?
        let modelID: String
        let input: InputProfile
        let frameTime: Double?
        let sourceDuration: CMTime?
        let isVideo: Bool
        let useCameraAuxiliary: Bool
    }

    private func buildCacheKey(for source: URL, grade: Grade, frameTime requestedFrameTime: Double?) async throws -> PreparedKey {
        let isVideo = GradeEngine.isVideo(source)
        let input = grade.input.supported(for: source)
        let frameTime: Double?
        let sourceDuration: CMTime?
        if isVideo {
            let info = try? await GradeEngine.videoInfo(source)
            sourceDuration = info.map { CMTime(seconds: max(0, $0.duration), preferredTimescale: 600_000) }
            if let explicit = requestedFrameTime, explicit.isFinite, explicit >= 0 {
                frameTime = explicit
            } else if grade.timeline.changesPlayback, let info {
                let segments = grade.timeline.segments(sourceDuration: info.duration)
                frameTime = segments.first(where: { !$0.isGap })?.sourceStart ?? 0
            } else {
                frameTime = 0
            }
        } else {
            frameTime = nil
            sourceDuration = nil
        }

        let auxKind = isVideo ? nil : imageIOProvider.availableDepthKind(for: source)
        let useCameraAuxiliary = auxKind != nil
        let mlModelID = engine.modelID
        let mlModelVersion = await engine.modelVersion()
        let modelID: String
        let modelVersion: String
        if let auxKind {
            modelID = auxKind.modelID
            modelVersion = "imageio-aux-depth-v1"
        } else {
            modelID = mlModelID
            modelVersion = mlModelVersion
        }

        let frameMilliseconds = frameTime.map { Int64(($0 * 1000.0).rounded()) }
        let params = CacheParameters(
            frameMilliseconds: frameMilliseconds,
            input: input.rawValue,
            rawLensCorrection: isVideo ? nil : grade.geometry.rawLensCorrection,
            analysisLongEdge: Self.analysisLongEdge,
            temporalAlgorithmVersion: DepthStabilizer.algorithmVersion
        )
        guard let fingerprint = SourceFingerprint(source) else {
            throw LuttyError.message("Source file is missing or unreadable: \(source.lastPathComponent).")
        }
        let key = try AnalysisCacheKey(
            source: fingerprint,
            featureID: "depth.map",
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: Self.schemaVersion
        )
        let mlFallbackKey: AnalysisCacheKey? = if useCameraAuxiliary {
            try AnalysisCacheKey(
                source: fingerprint,
                featureID: "depth.map",
                modelID: mlModelID,
                modelVersion: mlModelVersion,
                parameters: params,
                schemaVersion: Self.schemaVersion
            )
        } else {
            nil
        }
        return PreparedKey(
            key: key,
            mlFallbackKey: mlFallbackKey,
            fingerprint: fingerprint,
            modelID: modelID,
            input: input,
            frameTime: frameTime,
            sourceDuration: sourceDuration,
            isVideo: isVideo,
            useCameraAuxiliary: useCameraAuxiliary
        )
    }

    /// Canonical neutral display-rendered input image for depth estimation (Plan 11: LogRendering.neutral, no style).
    private static func analysisInput(
        source: URL,
        isVideo: Bool,
        input: InputProfile,
        lensCorrection: Bool,
        frameTime: Double?
    ) async throws -> (image: CGImage, frameTime: Double?) {
        let engine = GradeEngine(context: analysisContext)
        let rawImage: CIImage
        let actualTime: Double?
        if isVideo {
            let requested = frameTime ?? 0
            let scrubber = VideoScrubber(source: source, longEdge: analysisLongEdge, input: input)
            let frame = try await scrubber.frame(at: requested, precision: .exact)
            rawImage = frame.image
            actualTime = frame.time
        } else {
            rawImage = try engine.openStill(source, preview: true, lensCorrection: lensCorrection, input: input)
            actualTime = nil
        }

        var reduced = Grade()
        reduced.input = input
        reduced.rendering = .neutral
        reduced.autoMode = .off

        let prepared: CIImage = reduced.rendersScene
            ? engine.renderScene(rawImage, with: reduced, auto: nil)
            : engine.normalize(rawImage, with: reduced)

        let extent = prepared.extent
        let longEdge = max(extent.width, extent.height)
        guard !extent.isInfinite, !extent.isEmpty, longEdge.isFinite, longEdge > 0 else {
            throw LuttyError.message("Could not decode depth analysis image for \(source.lastPathComponent).")
        }
        let aligned = extent.origin == .zero
            ? prepared
            : prepared.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))

        let scale = min(1.0, CGFloat(analysisLongEdge) / longEdge)
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let sized: CIImage
        if scale < 1.0 {
            let scaleY = Double(height) / Double(extent.height)
            let aspect = (Double(width) / Double(extent.width)) / scaleY
            sized = aligned.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": scaleY,
                "inputAspectRatio": aspect,
            ]).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        } else {
            sized = aligned.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        }

        guard let cgImage = analysisContext.createCGImage(
            sized,
            from: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        ) else {
            throw LuttyError.message("Could not render depth analysis image for \(source.lastPathComponent).")
        }
        return (cgImage, actualTime)
    }

    private static func extractGuideLuma(from image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var gray = [UInt8](repeating: 0, count: width * height)
        let ok = gray.withUnsafeMutableBytes { dst -> Bool in
            guard let ctx = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? gray : nil
    }

    // MARK: - 16-bit PNG Export & Persistent Payload Serialization

    private struct CachedPayload: Codable {
        let v: Int
        let width: Int
        let height: Int
        let frameTime: Double?
        let origin: DepthOrigin
        let statistics: DepthMapStatistics
        let png16: Data
    }

    /// Encodes a 16-bit grayscale `CGImage` as a lossless 16-bit grayscale PNG (`depth export` and disk cache).
    public static func encodeGray16PNG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create 16-bit PNG encoder for depth map.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Could not finalize 16-bit PNG for depth map.")
        }
        return data as Data
    }

    private static func encodePayload(_ map: DepthMap) throws -> Data {
        let png = try encodeGray16PNG(map.image)
        let payload = CachedPayload(
            v: payloadVersion,
            width: map.width,
            height: map.height,
            frameTime: map.frameTime,
            origin: map.origin,
            statistics: map.statistics,
            png16: png
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(payload)
    }

    private static func decodePayload(_ data: Data, key: String, modelID: String) -> DepthMap? {
        guard let payload = try? PropertyListDecoder().decode(CachedPayload.self, from: data),
              payload.v == payloadVersion,
              payload.width > 0, payload.height > 0,
              let src = CGImageSourceCreateWithData(payload.png16 as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil),
              decoded.width == payload.width, decoded.height == payload.height,
              let pixels = DepthMap.extractGray16(from: decoded),
              let canonical = DepthMap.makeGray16Image(pixels: pixels, width: payload.width, height: payload.height) else {
            return nil
        }
        return DepthMap(
            key: key,
            image: canonical,
            frameTime: payload.frameTime,
            modelID: modelID,
            origin: payload.origin,
            statistics: payload.statistics,
            pixels: pixels
        )
    }

    private static func elapsedMillis(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return max(0, Int((Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15).rounded()))
    }
}
