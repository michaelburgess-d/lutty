import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Resolves and caches smart-mask mattes for both preview and export.
/// Lookup order: memory NSCache -> persistent `AnalysisCache` -> camera ImageIO matte / SAM 2.1 / Vision provider.
/// Identical concurrent requests share one in-flight task.
public actor SmartMaskResolver {
    public static let live = SmartMaskResolver()
    @TaskLocal public static var override: SmartMaskResolver?

    static let analysisLongEdge = 1024
    private static let schemaVersion = 1
    private static let payloadVersion = 1

    private let provider: any SmartMatteProvider
    private let samProvider: SAM2MatteProvider
    private let imageIOProvider: ImageIOMatteProvider
    private let objectDetectionEngine: ObjectDetectionEngine
    private let cache: AnalysisCache?
    private let scheduler: AnalysisScheduler
    private let memoryCache: NSCache<NSString, SmartMatte>
    private let inFlight = SingleFlightGroup<String, SmartMatte>()

    /// Tiny LRU of decoded analysis frames so 60 ms hover ticks never re-develop RAW or
    /// re-seek video when the SAM embedding (or the frame itself) is already warm.
    private static let analysisImageLRUCapacity = 4
    private var analysisImageLRU: [(key: String, image: CGImage, frameTime: Double?)] = []

    package init(
        provider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live,
        imageIOProvider: ImageIOMatteProvider = ImageIOMatteProvider(),
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared,
        objectDetectionEngine: ObjectDetectionEngine = .live
    ) {
        self.provider = provider
        self.samProvider = samProvider
        self.imageIOProvider = imageIOProvider
        self.objectDetectionEngine = objectDetectionEngine
        self.cache = cache
        self.scheduler = scheduler
        let mem = NSCache<NSString, SmartMatte>()
        mem.totalCostLimit = 32 * 1024 * 1024
        mem.countLimit = 48
        self.memoryCache = mem
    }

    /// Returns camera-made ImageIO auxiliary matte kinds available on a still file (Plan 94).
    public nonisolated func availableCameraMattes(for source: URL) -> [SmartMaskKind] {
        imageIOProvider.availableMattes(for: source)
    }

    /// Runs on-device single-frame object detection on the canonical neutral-rendered analysis frame
    /// (`<= 1024 px` long edge) and returns detected objects ordered by area descending with
    /// `confidence >= minConfidence`.
    public func detectObjects(
        source: URL,
        grade: Grade,
        sourceTime: Double? = nil,
        minConfidence: Double = 0
    ) async throws -> [DetectedObject] {
        try Task.checkCancellation()
        let isVideo = GradeEngine.isVideo(source)
        let inputProfile = grade.input.supported(for: source)
        let input = try await Self.analysisInput(
            source: source,
            isVideo: isVideo,
            input: inputProfile,
            lensCorrection: grade.geometry.rawLensCorrection,
            frameTime: isVideo ? (sourceTime ?? 0) : nil
        )
        try Task.checkCancellation()
        let detections = try await objectDetectionEngine.detect(in: input.image, at: input.frameTime)
        let threshold = minConfidence.isFinite ? max(0.0, minConfidence) : 0.0
        return detections.filter { $0.confidence >= threshold }
    }

    /// Canonical SAM `imageCacheKey` shared by resolver and tracker so interactive and
    /// tracked frames hit the same `ImageEncoder` embedding instead of evicting each other.
    package static func imageCacheKey(
        fingerprintDesc: String,
        input: InputProfile,
        rawLensCorrection: Bool,
        frameTime: Double?
    ) -> String {
        let timeTag = frameTime.map { String(Int64(($0 * 1000.0).rounded())) } ?? "still"
        return "\(fingerprintDesc)|\(input.rawValue)|\(rawLensCorrection ? 1 : 0)|\(timeTag)"
    }

    /// Partitions Click prompts to the keyframe group nearest `frameTime`.
    /// Prompts without `sourceTime` (stills / legacy) always apply; when no prompt carries
    /// a timestamp — or no frame time is known — all prompts are returned unchanged.
    package static func partitionedPrompts(
        _ prompts: [SmartMaskPrompt],
        forFrameTime frameTime: Double?,
        segmentID: UUID? = nil
    ) -> [SmartMaskPrompt] {
        let timestamped = prompts.filter { $0.sourceTime != nil }
        guard !timestamped.isEmpty, let frameTime, frameTime.isFinite else { return prompts }
        // Nearest distinct prompt time (quantized to milliseconds like cache keys).
        var nearest: Double?
        var nearestDist = Double.infinity
        for prompt in timestamped {
            guard let t = prompt.sourceTime, t.isFinite else { continue }
            let d = abs(t - frameTime)
            if d < nearestDist {
                nearestDist = d
                nearest = t
            }
        }
        guard let nearest else { return prompts }
        return prompts.filter { prompt in
            guard let t = prompt.sourceTime else { return true }
            guard abs(t - nearest) <= 0.0015 else { return false }
            if let segmentID, let promptSegment = prompt.segmentID {
                return promptSegment == segmentID
            }
            return true
        }
    }

    /// Returns the keyframe prompt group anchored *at* `frameTime` (within `tolerance`),
    /// or `nil` when no timestamped group lives there. Used by video tracking to re-anchor.
    package static func keyframePrompts(
        _ prompts: [SmartMaskPrompt],
        atFrameTime frameTime: Double,
        tolerance: Double
    ) -> [SmartMaskPrompt]? {
        guard frameTime.isFinite else { return nil }
        let hasNearby = prompts.contains {
            guard let t = $0.sourceTime, t.isFinite else { return false }
            return abs(t - frameTime) <= tolerance
        }
        guard hasNearby else { return nil }
        let group = partitionedPrompts(prompts, forFrameTime: frameTime)
        return group.isEmpty ? nil : group
    }

    private func cachedAnalysisInput(
        source: URL,
        isVideo: Bool,
        input: InputProfile,
        lensCorrection: Bool,
        frameTime: Double?,
        lruKey: String
    ) async throws -> (image: CGImage, frameTime: Double?) {
        if let idx = analysisImageLRU.firstIndex(where: { $0.key == lruKey }) {
            let hit = analysisImageLRU.remove(at: idx)
            analysisImageLRU.append(hit)
            return (hit.image, hit.frameTime)
        }
        let decoded = try await Self.analysisInput(
            source: source, isVideo: isVideo, input: input,
            lensCorrection: lensCorrection, frameTime: frameTime
        )
        analysisImageLRU.removeAll { $0.key == lruKey }
        analysisImageLRU.append((lruKey, decoded.image, decoded.frameTime))
        if analysisImageLRU.count > Self.analysisImageLRUCapacity {
            analysisImageLRU.removeFirst(analysisImageLRU.count - Self.analysisImageLRUCapacity)
        }
        return decoded
    }

    /// Runs lightweight SAM 2.1 hover preview at `hoverPoint` (normalized `[0, 1]^2`, top-left origin).
    /// Checks the cached `ImageEncoder` embedding *before* decoding any media; only an
    /// embedding miss decodes the analysis frame (LRU-cached) and runs `ImageEncoder`
    /// through `AnalysisScheduler` (`.heavy` / `.interactive`). Cache hits run
    /// `PromptEncoder + MaskDecoder` directly so hover stays sub-20 ms.
    package func previewClickMatte(
        hoverPoint: CGPoint,
        existingPrompts: [SmartMaskPrompt] = [],
        positive: Bool = true,
        source: URL,
        grade: Grade,
        sourceTime: Double? = nil
    ) async throws -> SmartMatteResult {
        try Task.checkCancellation()
        let isVideo = GradeEngine.isVideo(source)
        let inputProfile = grade.input.supported(for: source)
        let lensCorrection = grade.geometry.rawLensCorrection
        let requestedTime: Double? = isVideo ? (sourceTime ?? 0) : nil
        let fp = SourceFingerprint(source).map { String(describing: $0) } ?? source.standardizedFileURL.path
        let requestedKey = Self.imageCacheKey(
            fingerprintDesc: fp, input: inputProfile,
            rawLensCorrection: lensCorrection, frameTime: requestedTime
        )
        let framePrompts = Self.partitionedPrompts(existingPrompts, forFrameTime: requestedTime)

        // 1. Zero-decode fast path: cached embedding for the requested frame.
        if let encoding = await samProvider.cachedEncoding(forKey: requestedKey) {
            return try await samProvider.previewMatte(
                hoverPoint: hoverPoint,
                existingPrompts: framePrompts,
                positive: positive,
                encoding: encoding
            )
        }

        // 2. Decode the analysis frame once (LRU-cached across hover ticks).
        let input = try await cachedAnalysisInput(
            source: source, isVideo: isVideo, input: inputProfile,
            lensCorrection: lensCorrection, frameTime: requestedTime, lruKey: requestedKey
        )
        let key = Self.imageCacheKey(
            fingerprintDesc: fp, input: inputProfile,
            rawLensCorrection: lensCorrection, frameTime: input.frameTime
        )

        // 3. Decoded PTS may differ from requested time — re-check before scheduling encode.
        if key != requestedKey, let encoding = await samProvider.cachedEncoding(forKey: key) {
            return try await samProvider.previewMatte(
                hoverPoint: hoverPoint,
                existingPrompts: framePrompts,
                positive: positive,
                encoding: encoding
            )
        }

        // 4. True miss: gate the `ImageEncoder` run through the scheduler.
        guard let fingerprint = SourceFingerprint(source) else {
            return try await samProvider.previewMatte(
                hoverPoint: hoverPoint,
                existingPrompts: framePrompts,
                positive: positive,
                image: input.image,
                imageCacheKey: key
            )
        }
        let hoverKey = try AnalysisCacheKey(
            source: fingerprint,
            featureID: SmartMaskKind.click.featureID,
            modelID: samProvider.modelID,
            modelVersion: await samProvider.modelVersion(),
            parameters: [
                "hover": "\(Int64((Double(hoverPoint.x) * 1_000_000).rounded())),\(Int64((Double(hoverPoint.y) * 1_000_000).rounded())),\(positive ? 1 : 0)",
                "frame": key,
            ],
            schemaVersion: Self.schemaVersion
        )
        let request = AnalysisJobRequest(
            cacheKey: hoverKey,
            title: "Click Mask Preview",
            featureID: SmartMaskKind.click.featureID,
            sourceURL: source,
            modelID: samProvider.modelID,
            weightClass: .heavy,
            priority: .interactive
        )
        let samProvider = self.samProvider
        let image = input.image
        return try await scheduler.submit(request) { context in
            try await context.checkpoint()
            return try await samProvider.previewMatte(
                hoverPoint: hoverPoint,
                existingPrompts: framePrompts,
                positive: positive,
                image: image,
                imageCacheKey: key
            )
        }
    }

    /// Tracks a video smart mask across `scope` (`.segment` or `.clip`) using this resolver's configured
    /// providers and cache.
    package func track(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        scope: MaskTrackScope = .segment,
        anchorSourceTime: Double? = nil,
        priority: AnalysisPriority = .interactive,
        scheduler: AnalysisScheduler? = nil,
        forceRetrack: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> MaskTrackResult {
        if config.kind == .object {
            let result = try await ObjectTracker.track(
                config: config,
                source: source,
                grade: grade,
                scope: scope,
                anchorSourceTime: anchorSourceTime,
                priority: priority,
                cache: cache,
                scheduler: scheduler ?? self.scheduler,
                visionProvider: provider,
                samProvider: samProvider,
                objectDetectionEngine: objectDetectionEngine,
                forceRetrack: forceRetrack,
                onProgress: onProgress
            )
            return result.maskTrackResult
        }
        return try await SmartMaskTracker.track(
            config: config,
            source: source,
            grade: grade,
            scope: scope,
            anchorSourceTime: anchorSourceTime,
            priority: priority,
            cache: cache,
            scheduler: scheduler ?? self.scheduler,
            visionProvider: provider,
            samProvider: samProvider,
            forceRetrack: forceRetrack,
            onProgress: onProgress
        )
    }

    /// Tracks a video object smart mask (`kind == .object`) using this resolver's configured
    /// providers and cache, returning the full `ObjectTrackResult` including confidence sidecar.
    package func trackObject(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        scope: MaskTrackScope = .segment,
        anchorSourceTime: Double? = nil,
        priority: AnalysisPriority = .interactive,
        scheduler: AnalysisScheduler? = nil,
        forceRetrack: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> ObjectTrackResult {
        try await ObjectTracker.track(
            config: config,
            source: source,
            grade: grade,
            scope: scope,
            anchorSourceTime: anchorSourceTime,
            priority: priority,
            cache: cache,
            scheduler: scheduler ?? self.scheduler,
            visionProvider: provider,
            samProvider: samProvider,
            objectDetectionEngine: objectDetectionEngine,
            forceRetrack: forceRetrack,
            onProgress: onProgress
        )
    }

    /// Looks up the cached confidence sidecar for an object track (`kind == .object`).
    package func objectTrackSidecar(
        for config: SmartMaskConfig,
        source: URL,
        grade: Grade
    ) async -> ObjectTrackSidecar? {
        guard let cache else { return nil }
        return await ObjectTracker.sidecar(
            for: config,
            source: source,
            grade: grade,
            cache: cache,
            visionProvider: provider,
            samProvider: samProvider
        )
    }

    /// Looks up an existing cached `.lmask` track handle for `config` on `source`.
    package func cachedTrack(for config: SmartMaskConfig, source: URL, grade: Grade) async -> MaskTrackHandle? {
        guard let cache else { return nil }
        if config.kind == .object {
            return await ObjectTracker.cachedTrack(
                config: config,
                source: source,
                grade: grade,
                cache: cache,
                visionProvider: provider,
                samProvider: samProvider
            )
        }
        return await SmartMaskTracker.anyCachedTrack(
            config: config,
            source: source,
            grade: grade,
            cache: cache,
            visionProvider: provider,
            samProvider: samProvider
        )
    }

    /// Computes or loads a matte for one smart-mask config, sharing in-flight work.
    public func matte(for config: SmartMaskConfig, source: URL, grade: Grade) async throws -> SmartMatte {
        try await matteStatus(for: config, source: source, grade: grade).matte
    }

    /// Computes or loads a matte and reports whether it was served from memory or disk cache.
    public func matteStatus(for config: SmartMaskConfig, source: URL, grade: Grade) async throws -> (matte: SmartMatte, cacheHit: Bool) {
        try Task.checkCancellation()
        guard config.kind.isSupported else {
            throw LuttyError.message("Unsupported smart mask kind: \(config.kind.rawValue).")
        }
        if config.kind == .depth {
            let depthResolver = DepthResolver.override ?? .live
            let map: DepthMap
            let cacheHit: Bool
            if let existingMap = grade.depthMap,
               await depthResolver.matchesCacheKey(existingMap, for: source, grade: grade, frameTime: config.sourceTime) {
                map = existingMap
                cacheHit = true
            } else {
                let resolved = try await depthResolver.depthMapStatus(
                    for: source,
                    grade: grade,
                    frameTime: config.sourceTime
                )
                map = resolved.map
                cacheHit = resolved.cacheHit
            }
            let range = config.depthRange ?? DepthMaskRange()
            guard let matte = Self.evaluateDepthMatte(from: map, range: range, atSourceTime: config.sourceTime) else {
                throw LuttyError.message("Could not evaluate depth range mask.")
            }
            return (matte, cacheHit)
        }
        if config.kind == .click && config.prompts.isEmpty {
            throw LuttyError.message("Click mask requires at least one point or box prompt.")
        }
        if config.kind == .object {
            guard let objectTrack = config.objectTrack, !objectTrack.keyframes.isEmpty else {
                throw LuttyError.message("Object mask requires an objectTrack with at least one keyframe.")
            }
            try objectTrack.validate()
        }
        let prepared = try await buildCacheKey(for: config, source: source, grade: grade)
        let digest = prepared.key.digest

        let trackHandle: MaskTrackHandle? = if prepared.isVideo, let cache {
            if config.kind == .object {
                await ObjectTracker.cachedTrack(
                    config: config, source: source, grade: grade,
                    cache: cache, visionProvider: provider, samProvider: samProvider
                )
            } else {
                await SmartMaskTracker.anyCachedTrack(
                    config: config, source: source, grade: grade,
                    cache: cache, visionProvider: provider, samProvider: samProvider
                )
            }
        } else {
            nil
        }

        func attachingTrack(_ base: SmartMatte) -> SmartMatte {
            guard trackHandle != nil || prepared.sourceDuration != nil else { return base }
            let resolvedIsEmpty = trackHandle.map { $0.frameCount == 0 } ?? base.isEmpty
            if base.track == trackHandle && base.sourceDuration == prepared.sourceDuration && base.isEmpty == resolvedIsEmpty {
                return base
            }
            return SmartMatte(
                key: base.key,
                image: base.image,
                instanceCount: base.instanceCount,
                coverage: base.coverage,
                frameTime: base.frameTime,
                isEmpty: resolvedIsEmpty,
                modelID: base.modelID,
                origin: base.origin,
                track: trackHandle,
                sourceDuration: prepared.sourceDuration
            )
        }

        if let memHit = memoryCache.object(forKey: digest as NSString) {
            return (attachingTrack(memHit), true)
        }

        let snapshot = try? cache?.get([prepared.key])
        if let data = snapshot?.hits[prepared.key],
           let decoded = Self.decodePayload(data, key: digest, modelID: prepared.modelID) {
            storeInMemory(decoded)
            return (attachingTrack(decoded), true)
        }

        let provider = self.provider
        let samProvider = self.samProvider
        let imageIOProvider = self.imageIOProvider
        let objectDetectionEngine = self.objectDetectionEngine
        let scheduler = self.scheduler
        let preparedKey = prepared.key
        let inputProfile = prepared.input
        let lensCorrection = grade.geometry.rawLensCorrection
        let frameTime = prepared.frameTime
        let isVideo = prepared.isVideo
        let modelID = prepared.modelID
        let normalizedInstances = prepared.instances
        let kind = config.kind
        let prompts = config.prompts
        let objectTrack = config.objectTrack
        let useCameraAuxiliary = prepared.useCameraAuxiliary
        let fingerprintDesc = prepared.fingerprint.map { String(describing: $0) } ?? source.standardizedFileURL.path

        let snapshotGeneration = snapshot?.generation
        let matte = try await inFlight.run(key: digest, priority: .userInitiated) { [weak self] in
            try Task.checkCancellation()
            let input = try await Self.analysisInput(
                source: source,
                isVideo: isVideo,
                input: inputProfile,
                lensCorrection: lensCorrection,
                frameTime: frameTime
            )
            try Task.checkCancellation()
            let result: SmartMatteResult
            var resolvedModelID = modelID
            if useCameraAuxiliary {
                let targetSize = CGSize(width: input.image.width, height: input.image.height)
                if let aux = try imageIOProvider.matte(kind: kind, source: source, targetSize: targetSize) {
                    result = aux
                } else if kind.isCameraAuxiliary {
                    let empty = try SmartMatteResult.empty(width: input.image.width, height: input.image.height, instanceCount: 0)
                    result = SmartMatteResult(image: empty.image, instanceCount: 0, coverage: 0, isEmpty: true, origin: .cameraAuxiliary)
                } else {
                    resolvedModelID = provider.modelID(kind: kind, instances: normalizedInstances)
                    let visionRequest = AnalysisJobRequest(
                        cacheKey: preparedKey,
                        title: "\(kind.title) Mask",
                        featureID: kind.featureID,
                        sourceURL: source,
                        modelID: resolvedModelID,
                        weightClass: .light,
                        priority: .interactive
                    )
                    result = try await scheduler.submit(visionRequest) { context in
                        try await context.checkpoint()
                        return try provider.matte(kind: kind, instances: normalizedInstances, image: input.image)
                    }
                }
            } else if kind.isCameraAuxiliary {
                let empty = try SmartMatteResult.empty(width: input.image.width, height: input.image.height, instanceCount: 0)
                result = SmartMatteResult(image: empty.image, instanceCount: 0, coverage: 0, isEmpty: true, origin: .cameraAuxiliary)
            } else if kind == .click {
                let imageKey = Self.imageCacheKey(
                    fingerprintDesc: fingerprintDesc, input: inputProfile,
                    rawLensCorrection: lensCorrection, frameTime: input.frameTime
                )
                let framePrompts = Self.partitionedPrompts(
                    prompts, forFrameTime: input.frameTime ?? frameTime
                )
                let clickRequest = AnalysisJobRequest(
                    cacheKey: preparedKey,
                    title: "Click Mask",
                    featureID: kind.featureID,
                    sourceURL: source,
                    modelID: samProvider.modelID,
                    weightClass: .heavy,
                    priority: .interactive
                )
                result = try await scheduler.submit(clickRequest) { context in
                    try await context.checkpoint()
                    return try await samProvider.matte(prompts: framePrompts, image: input.image, imageCacheKey: imageKey)
                }
            } else if kind == .object, let objectTrack {
                guard let keyframe = Self.selectKeyframe(
                    from: objectTrack,
                    forSourceTime: input.frameTime ?? frameTime,
                    isVideo: isVideo
                ) else {
                    throw LuttyError.message("Object mask requires an objectTrack with at least one keyframe.")
                }
                let stickySplit: (positives: [StyleBrushStroke], erases: [StyleBrushStroke])? =
                    if keyframe.seed == .stickyStroke && !keyframe.stickyStrokes.isEmpty {
                        (
                            positives: keyframe.stickyStrokes.filter { !$0.erases },
                            erases: keyframe.stickyStrokes.filter { $0.erases }
                        )
                    } else {
                        nil
                    }
                let objectPrompts = Self.objectPrompts(for: keyframe)
                let imageKey = Self.imageCacheKey(
                    fingerprintDesc: fingerprintDesc, input: inputProfile,
                    rawLensCorrection: lensCorrection, frameTime: input.frameTime
                )
                let objectRequest = AnalysisJobRequest(
                    cacheKey: preparedKey,
                    title: "Object Mask",
                    featureID: kind.featureID,
                    sourceURL: source,
                    modelID: samProvider.modelID,
                    weightClass: .heavy,
                    priority: .interactive
                )
                do {
                    guard !objectPrompts.isEmpty else {
                        throw LuttyError.message("Object mask keyframe has no valid prompts.")
                    }
                    result = try await scheduler.submit(objectRequest) { context in
                        try await context.checkpoint()
                        return try await samProvider.matte(prompts: objectPrompts, image: input.image, imageCacheKey: imageKey)
                    }
                    resolvedModelID = samProvider.modelID
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    resolvedModelID = ObjectDetectionEngine.fallbackModelID
                    do {
                        if let stickySplit {
                            result = try await objectDetectionEngine.segmentSticky(
                                strokes: stickySplit.positives,
                                eraseStrokes: stickySplit.erases,
                                in: input.image
                            )
                        } else {
                            let validFrameTime = input.frameTime.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
                            let reconstructed = DetectedObject(
                                label: objectTrack.label,
                                confidence: ObjectDetectionEngine.foregroundInstanceConfidenceHint,
                                bounds: keyframe.bounds,
                                sourceTime: validFrameTime,
                                instanceIndex: nil
                            )
                            result = try await objectDetectionEngine.segment(object: reconstructed, in: input.image)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        result = try SmartMatteResult.empty(width: input.image.width, height: input.image.height, instanceCount: 0)
                    }
                }
            } else {
                // Vision Subject/Person go through the scheduler so ANE work respects
                // thermal / memory-pressure arbitration instead of racing heavy jobs.
                let visionRequest = AnalysisJobRequest(
                    cacheKey: preparedKey,
                    title: "\(kind.title) Mask",
                    featureID: kind.featureID,
                    sourceURL: source,
                    modelID: provider.modelID(kind: kind, instances: normalizedInstances),
                    weightClass: .light,
                    priority: .interactive
                )
                result = try await scheduler.submit(visionRequest) { context in
                    try await context.checkpoint()
                    return try provider.matte(kind: kind, instances: normalizedInstances, image: input.image)
                }
            }
            let computed = SmartMatte(
                key: digest,
                image: result.image,
                instanceCount: result.instanceCount,
                coverage: result.coverage,
                frameTime: input.frameTime,
                isEmpty: result.isEmpty,
                modelID: resolvedModelID,
                origin: result.origin
            )
            // Persist before releasing coalesced waiters so a following caller never misses
            // memory/disk cache and late cancellation cannot drop the computed result.
            // Skip persisting SAM-unavailable Vision fallbacks under the SAM cache key so
            // subsequent runs retry SAM once available and never mis-label cached modelIDs.
            if !(kind == .object && resolvedModelID != modelID) {
                await self?.recordComputedMatte(computed, prepared: prepared, source: source, generation: snapshotGeneration)
            }
            return computed
        }

        return (attachingTrack(matte), false)
    }

    private func recordComputedMatte(_ matte: SmartMatte, prepared: PreparedKey, source: URL, generation: String?) {
        guard memoryCache.object(forKey: matte.key as NSString) == nil else { return }
        storeInMemory(matte)
        if let cache, let fingerprint = prepared.fingerprint, SourceFingerprint(source) == fingerprint,
           let payload = try? Self.encodePayload(matte) {
            // If payload exceeds cache limit (e.g. > 2 MiB), keep in memory only.
            try? cache.put(payload, for: prepared.key, generation: generation)
        }
    }

    /// Evaluates a 8-bit `SmartMatte` from `map` and `range` (selecting the tracked frame at `sourceTime` when
    /// available) and measures its real non-zero coverage.
    package static func evaluateDepthMatte(
        from map: DepthMap,
        range: DepthMaskRange,
        atSourceTime sourceTime: Double? = nil
    ) -> SmartMatte? {
        let frameImage: CGImage
        let frameTag: String
        let resolvedFrameTime: Double?
        if let track = map.track,
           let seconds = sourceTime ?? map.frameTime,
           let tracked = track.frameWithTag(atSourceTime: CMTime(seconds: seconds, preferredTimescale: TimelineEdits.timeScale)) {
            frameImage = tracked.image
            frameTag = tracked.cacheTag
            resolvedFrameTime = seconds
        } else {
            frameImage = map.image
            frameTag = map.key
            resolvedFrameTime = map.frameTime
        }
        guard let evaluated = DepthKernels.evaluateDepthRangeMask(
            depthImage: frameImage,
            cacheTag: frameTag,
            range: range
        ) else { return nil }
        let stats = SmartMatteRefinement.extractGray8(from: evaluated.image)
            .map { SmartMatteResult.measure(gray8: $0) }
        return SmartMatte(
            key: map.key,
            image: evaluated.image,
            instanceCount: (stats?.isEmpty ?? false) ? 0 : 1,
            coverage: stats?.coverage ?? 0,
            frameTime: resolvedFrameTime,
            isEmpty: false,
            modelID: map.modelID,
            origin: map.origin.smartMaskOrigin,
            track: nil,
            depthMap: map,
            sourceDuration: map.sourceDuration
        )
    }

    /// Read-only lookup: returns a cached matte from memory or `AnalysisCache` without running inference.
    public func cachedMatte(for config: SmartMaskConfig, source: URL, grade: Grade) async -> SmartMatte? {
        if config.kind == .depth {
            let depthResolver = DepthResolver.override ?? .live
            let map: DepthMap?
            if let existing = grade.depthMap,
               await depthResolver.matchesCacheKey(existing, for: source, grade: grade, frameTime: config.sourceTime) {
                map = existing
            } else {
                map = await depthResolver.cachedDepthMap(for: source, grade: grade, frameTime: config.sourceTime)
            }
            guard let map else { return nil }
            let range = config.depthRange ?? DepthMaskRange()
            return Self.evaluateDepthMatte(from: map, range: range, atSourceTime: config.sourceTime)
        }
        guard config.kind.isSupported,
              !(config.kind == .click && config.prompts.isEmpty),
              !(config.kind == .object && (config.objectTrack == nil || config.objectTrack?.keyframes.isEmpty == true)),
              let prepared = try? await buildCacheKey(for: config, source: source, grade: grade) else {
            return nil
        }
        let digest = prepared.key.digest
        let base: SmartMatte?
        if let memHit = memoryCache.object(forKey: digest as NSString) {
            base = memHit
        } else if let snapshot = try? cache?.get([prepared.key]),
                  let data = snapshot.hits[prepared.key],
                  let decoded = Self.decodePayload(data, key: digest, modelID: prepared.modelID) {
            storeInMemory(decoded)
            base = decoded
        } else {
            base = nil
        }
        let track: MaskTrackHandle? = if prepared.isVideo, let cache {
            if config.kind == .object {
                await ObjectTracker.cachedTrack(
                    config: config, source: source, grade: grade,
                    cache: cache, visionProvider: provider, samProvider: samProvider
                )
            } else {
                await SmartMaskTracker.anyCachedTrack(
                    config: config, source: source, grade: grade,
                    cache: cache, visionProvider: provider, samProvider: samProvider
                )
            }
        } else {
            nil
        }
        if let base {
            if let track {
                return SmartMatte(
                    key: base.key,
                    image: base.image,
                    instanceCount: base.instanceCount,
                    coverage: base.coverage,
                    frameTime: base.frameTime,
                    isEmpty: track.frameCount == 0,
                    modelID: base.modelID,
                    origin: base.origin,
                    track: track,
                    sourceDuration: prepared.sourceDuration
                )
            }
            return base
        }
        if let track {
            let anchorCM = CMTime(seconds: max(0, prepared.frameTime ?? 0), preferredTimescale: 600_000)
            if let anchorImage = track.frame(atSourceTime: anchorCM) ?? track.decodeFrame(at: 0) {
                let stats = SmartMatteRefinement.extractGray8(from: anchorImage).map { SmartMatteResult.measure(gray8: $0) }
                return SmartMatte(
                    key: digest,
                    image: anchorImage,
                    instanceCount: (stats?.isEmpty ?? true) ? 0 : 1,
                    coverage: stats?.coverage ?? 0,
                    frameTime: prepared.frameTime,
                    isEmpty: track.frameCount == 0,
                    modelID: prepared.modelID,
                    origin: .model,
                    track: track,
                    sourceDuration: prepared.sourceDuration
                )
            }
        }
        return nil
    }

    /// Ensures every enabled smart layer with a style and positive strength has an up-to-date matte on `grade`.
    /// Replaces mattes whose key no longer matches (e.g. a grade copied from another file or after source edit).
    public func resolve(_ grade: Grade, source: URL) async throws -> Grade {
        var resolved = grade
        let active = Set(SmartMatteSet.activeIdentities(in: resolved.styleLayers))
        guard !active.isEmpty else { return resolved }
        var resolvedIdentities: Set<SmartMaskConfig.Identity> = []
        for layer in resolved.styleLayers where layer.enabled && layer.mask == .smart {
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
            guard strength > 0, let config = layer.smartMask, config.kind.isSupported else { continue }
            let isPromptedClick = config.kind == .click && !config.prompts.isEmpty
            guard layer.hasActiveContent || isPromptedClick else { continue }
            if config.kind == .click && config.prompts.isEmpty { continue }
            if config.kind == .object && (config.objectTrack == nil || config.objectTrack?.keyframes.isEmpty == true) { continue }
            let identity = config.identity
            guard active.contains(identity), resolvedIdentities.insert(identity).inserted else { continue }
            if config.kind == .depth {
                let depthResolver = DepthResolver.override ?? .live
                if let existing = resolved.smartMattes.matte(for: config),
                   let currentMap = resolved.depthMap,
                   existing.key == currentMap.key,
                   existing.depthMap == currentMap,
                   await depthResolver.matchesCacheKey(currentMap, for: source, grade: resolved, frameTime: config.sourceTime) {
                    continue
                }
                let matte = try await matte(for: config, source: source, grade: resolved)
                resolved.smartMattes.insert(matte, for: identity)
                if let map = matte.depthMap {
                    resolved.depthMap = map
                }
                continue
            }
            let prepared = try await buildCacheKey(for: config, source: source, grade: resolved)
            if let existing = resolved.smartMattes.matte(for: config), existing.key == prepared.key.digest {
                if prepared.isVideo && existing.track == nil,
                   let track = await cachedTrack(for: config, source: source, grade: resolved) {
                    let updated = SmartMatte(
                        key: existing.key, image: existing.image, instanceCount: existing.instanceCount,
                        coverage: existing.coverage, frameTime: existing.frameTime, isEmpty: track.frameCount == 0,
                        modelID: existing.modelID, origin: existing.origin,
                        track: track, sourceDuration: prepared.sourceDuration
                    )
                    resolved.smartMattes.insert(updated, for: identity)
                }
                continue
            }
            let matte = try await matte(for: config, source: source, grade: resolved)
            resolved.smartMattes.insert(matte, for: identity)
        }
        return resolved
    }

    private func storeInMemory(_ matte: SmartMatte) {
        let cost = matte.image.width * matte.image.height
        memoryCache.setObject(matte, forKey: matte.key as NSString, cost: cost)
    }

    // MARK: - Cache key & canonical input

    private struct CacheParameters: Encodable {
        let kind: String
        let instances: [Int]?
        let prompts: [SmartMaskPrompt.Canonical]?
        let objectTrack: String?
        let frameMilliseconds: Int64?
        let input: String
        let rawLensCorrection: Bool?
        let analysisLongEdge: Int
        let quality: String
    }

    private struct PreparedKey {
        let key: AnalysisCacheKey
        let fingerprint: SourceFingerprint?
        let modelID: String
        let input: InputProfile
        let instances: [Int]?
        let frameTime: Double?
        let sourceDuration: CMTime?
        let isVideo: Bool
        let useCameraAuxiliary: Bool
    }

    private func buildCacheKey(for config: SmartMaskConfig, source: URL, grade: Grade) async throws -> PreparedKey {
        let isVideo = GradeEngine.isVideo(source)
        let input = grade.input.supported(for: source)
        let instances = config.identity.instances
        let frameTime: Double?
        let sourceDuration: CMTime?
        if isVideo {
            let info = try? await GradeEngine.videoInfo(source)
            sourceDuration = info.map { CMTime(seconds: max(0, $0.duration), preferredTimescale: 600_000) }
            if let explicit = config.sourceTime, explicit.isFinite, explicit >= 0 {
                frameTime = explicit
            } else if config.kind == .object,
                      let seedTime = config.objectTrack?.keyframes.first?.sourceTime,
                      seedTime.isFinite, seedTime >= 0 {
                frameTime = seedTime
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

        let frameMilliseconds: Int64? = frameTime.map { Int64(($0 * 1000.0).rounded()) }
        let wantsCameraAuxiliary = !isVideo && (
            config.kind.isCameraAuxiliary ||
                (config.kind == .person && (instances == nil || instances?.isEmpty == true))
        )
        let useCameraAuxiliary = wantsCameraAuxiliary && imageIOProvider.availableMattes(for: source).contains(config.kind)

        let modelID: String
        let modelVersion: String
        if useCameraAuxiliary || config.kind.isCameraAuxiliary {
            modelID = ImageIOMatteProvider.modelID(for: config.kind)
            modelVersion = "imageio-aux-v1"
        } else if config.kind == .click || config.kind == .object {
            modelID = samProvider.modelID
            modelVersion = await samProvider.modelVersion()
        } else {
            modelID = provider.modelID(kind: config.kind, instances: instances)
            modelVersion = provider.modelVersion(kind: config.kind, instances: instances)
        }

        let canonicalPrompts = config.identity.prompts
        let objectTrackFragment: String? = if config.kind == .object {
            Self.objectTrackCacheFragment(for: config.identity.objectTrack)
        } else {
            nil
        }
        let parameters = CacheParameters(
            kind: config.kind.rawValue,
            instances: instances,
            prompts: canonicalPrompts.isEmpty ? nil : canonicalPrompts,
            objectTrack: objectTrackFragment,
            frameMilliseconds: frameMilliseconds,
            input: input.rawValue,
            rawLensCorrection: isVideo ? nil : grade.geometry.rawLensCorrection,
            analysisLongEdge: Self.analysisLongEdge,
            quality: "accurate"
        )
        guard let fingerprint = SourceFingerprint(source) else {
            throw LuttyError.message("Source file is missing or unreadable: \(source.lastPathComponent).")
        }
        let key = try AnalysisCacheKey(
            source: fingerprint,
            featureID: config.kind.featureID,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: parameters,
            schemaVersion: Self.schemaVersion
        )
        return PreparedKey(
            key: key,
            fingerprint: fingerprint,
            modelID: modelID,
            input: input,
            instances: instances,
            frameTime: frameTime,
            sourceDuration: sourceDuration,
            isVideo: isVideo,
            useCameraAuxiliary: useCameraAuxiliary
        )
    }

    package static func cacheKeyDigest(for config: SmartMaskConfig, source: URL, grade: Grade) async throws -> String {
        try await (Self.override ?? .live).buildCacheKey(for: config, source: source, grade: grade).key.digest
    }

    // MARK: - Object Track Seed Helpers

    /// Chooses the keyframe nearest `sourceTime` for video, or the first keyframe for stills.
    package static func selectKeyframe(
        from track: ObjectTrackRef,
        forSourceTime sourceTime: Double?,
        isVideo: Bool
    ) -> ObjectKeyframe? {
        guard !track.keyframes.isEmpty else { return nil }
        guard isVideo, let target = sourceTime, target.isFinite else {
            return track.keyframes.first
        }
        return track.keyframes.min { lhs, rhs in
            let dl = abs(lhs.sourceTime - target)
            let dr = abs(rhs.sourceTime - target)
            if dl != dr { return dl < dr }
            return lhs.sourceTime < rhs.sourceTime
        }
    }

    /// Builds SAM prompts (capped to `SmartMaskPrompt.maximumTokens`) from a keyframe:
    /// - When `keyframe.seed == .stickyStroke` and `keyframe.stickyStrokes` is non-empty, derives
    ///   prompts from `ObjectDetectionEngine.stickyPrompts(strokes:eraseStrokes:)` (splitting
    ///   strokes by `erases`) instead of `keyframe.prompts` whenever derivation succeeds.
    /// - Otherwise uses `keyframe.prompts` when non-empty, or falls back to a `.box` prompt from
    ///   `keyframe.bounds` plus a positive centre `.point` prompt when within the 14-token budget.
    package static func objectPrompts(for keyframe: ObjectKeyframe) -> [SmartMaskPrompt] {
        if keyframe.seed == .stickyStroke && !keyframe.stickyStrokes.isEmpty {
            let positiveStrokes = keyframe.stickyStrokes.filter { !$0.erases }
            let eraseStrokes = keyframe.stickyStrokes.filter { $0.erases }
            if let derived = ObjectDetectionEngine.stickyPrompts(
                strokes: positiveStrokes,
                eraseStrokes: eraseStrokes
            ), !derived.prompts.isEmpty {
                return derived.prompts
            }
        }
        if !keyframe.prompts.isEmpty {
            var kept: [SmartMaskPrompt] = []
            var tokens = 0
            for prompt in keyframe.prompts where prompt.isValid {
                if tokens + prompt.tokenCount <= SmartMaskPrompt.maximumTokens {
                    kept.append(prompt)
                    tokens += prompt.tokenCount
                }
            }
            if !kept.isEmpty {
                return kept
            }
        }
        let box = keyframe.bounds
        guard box.isValid else { return [] }
        let boxPrompt = SmartMaskPrompt(
            kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
            sourceTime: keyframe.sourceTime
        )
        var prompts = [boxPrompt]
        let centerX = min(1.0, max(0.0, box.x + box.width * 0.5))
        let centerY = min(1.0, max(0.0, box.y + box.height * 0.5))
        let centerPrompt = SmartMaskPrompt(
            kind: .point(x: centerX, y: centerY, positive: true),
            sourceTime: keyframe.sourceTime
        )
        let usedTokens = prompts.reduce(0) { $0 + $1.tokenCount }
        if centerPrompt.isValid, usedTokens + centerPrompt.tokenCount <= SmartMaskPrompt.maximumTokens {
            prompts.append(centerPrompt)
        }
        return prompts
    }

    package static func objectTrackCacheFragment(for identity: ObjectTrackRef.Identity?) -> String {
        guard let identity else { return "obj:v1:none" }
        let keyframesDesc = identity.keyframes.map { kf -> String in
            let box = "\(kf.box.x),\(kf.box.y),\(kf.box.width),\(kf.box.height)"
            let prompts = kf.prompts.map { p in
                "\(p.type):\(p.a),\(p.b),\(p.c),\(p.d):\(p.positive ? 1 : 0)"
            }.joined(separator: ",")
            let sticky = kf.stickyStrokeBounds.map {
                "\($0.x),\($0.y),\($0.width),\($0.height)"
            } ?? "none"
            let stickySig = kf.stickyStrokeCount > 0 ? "|\(kf.stickyStrokeSignature)" : ""
            return "\(kf.sourceTimeMilliseconds)|\(kf.seed.rawValue)|\(box)|[\(prompts)]|\(kf.stickyStrokeCount)|\(sticky)\(stickySig)"
        }.joined(separator: ";")
        return "obj:v1:\(identity.trackID.uuidString):[\(keyframesDesc)]"
    }

    /// Canonical analysis image: oriented, uncropped, neutral display rendering, at most 1024 px long edge,
    /// rendered to an 8-bit sRGB CGImage on the fixed `analysisContext`.
    private static func analysisInput(
        source: URL,
        isVideo: Bool,
        input: InputProfile,
        lensCorrection: Bool,
        frameTime: Double?
    ) async throws -> (image: CGImage, frameTime: Double?) {
        let engine = GradeEngine(context: SharedCIContexts.working)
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

        // Reduced grade: input profile only, neutral rendering, no LUT.
        var reduced = Grade()
        reduced.input = input
        reduced.rendering = .neutral
        reduced.autoMode = .off

        let prepared: CIImage
        if reduced.rendersScene {
            prepared = engine.renderScene(rawImage, with: reduced, auto: nil)
        } else {
            prepared = engine.normalize(rawImage, with: reduced)
        }

        let extent = prepared.extent
        let longEdge = max(extent.width, extent.height)
        guard !extent.isInfinite, !extent.isEmpty, longEdge.isFinite, longEdge > 0 else {
            throw LuttyError.message("Could not decode analysis image for \(source.lastPathComponent).")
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

        guard let cgImage = SharedCIContexts.working.createCGImage(
            sized,
            from: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        ) else {
            throw LuttyError.message("Could not render analysis image for \(source.lastPathComponent).")
        }
        return (cgImage, actualTime)
    }

    // MARK: - Payload serialization

    private struct CachedPayload: Codable {
        let v: Int
        let width: Int
        let height: Int
        let instanceCount: Int
        let coverage: Double
        let frameTime: Double?
        let origin: SmartMaskOrigin?
        let png: Data
    }

    package static func encodePNG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create PNG encoder for smart matte.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw LuttyError.message("Could not finalize PNG for smart matte.")
        }
        return data as Data
    }

    private static func encodePayload(_ matte: SmartMatte) throws -> Data {
        let png = try encodePNG(matte.image)
        let payload = CachedPayload(
            v: payloadVersion,
            width: matte.image.width,
            height: matte.image.height,
            instanceCount: matte.instanceCount,
            coverage: matte.coverage,
            frameTime: matte.frameTime,
            origin: matte.origin,
            png: png
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(payload)
    }

    private static func decodePayload(_ data: Data, key: String, modelID: String) -> SmartMatte? {
        guard let payload = try? PropertyListDecoder().decode(CachedPayload.self, from: data),
              payload.v == payloadVersion,
              payload.width > 0, payload.height > 0,
              let source = CGImageSourceCreateWithData(payload.png as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
              decoded.width == payload.width, decoded.height == payload.height else {
            return nil
        }
        let grayImage: CGImage
        if decoded.bitsPerComponent == 8 && decoded.bitsPerPixel == 8 &&
            decoded.alphaInfo == .none && decoded.colorSpace?.model == .monochrome {
            grayImage = decoded
        } else if let pixels = SmartMatteRefinement.extractGray8(from: decoded),
                  let converted = SmartMatteResult.makeGray8Image(pixels: pixels, width: payload.width, height: payload.height) {
            grayImage = converted
        } else {
            return nil
        }
        let isEmpty = payload.coverage <= 0 &&
            (SmartMatteRefinement.extractGray8(from: grayImage).map { SmartMatteResult.measure(gray8: $0).isEmpty } ?? true)
        return SmartMatte(
            key: key,
            image: grayImage,
            instanceCount: payload.instanceCount,
            coverage: payload.coverage,
            frameTime: payload.frameTime,
            isEmpty: isEmpty,
            modelID: modelID,
            origin: payload.origin ?? .model
        )
    }
}
