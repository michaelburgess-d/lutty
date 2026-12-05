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

    /// Single fixed CIContext for canonical analysis input, minimizing cross-context matte drift.
    private static let analysisContext = CIContext(options: GradeEngine.contextOptions)

    private struct InFlightEntry {
        let id: UUID
        let task: Task<SmartMatte, Error>
        var waiters: Int
    }

    private let provider: any SmartMatteProvider
    private let samProvider: SAM2MatteProvider
    private let imageIOProvider: ImageIOMatteProvider
    private let cache: AnalysisCache?
    private let scheduler: AnalysisScheduler
    private let memoryCache: NSCache<NSString, SmartMatte>
    private var inFlight: [String: InFlightEntry] = [:]

    package init(
        provider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live,
        imageIOProvider: ImageIOMatteProvider = ImageIOMatteProvider(),
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared
    ) {
        self.provider = provider
        self.samProvider = samProvider
        self.imageIOProvider = imageIOProvider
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

    /// Runs lightweight SAM 2.1 hover preview at `hoverPoint` (normalized `[0, 1]^2`, top-left origin),
    /// reusing the cached `ImageEncoder` embedding for the current frame.
    package func previewClickMatte(
        hoverPoint: CGPoint,
        existingPrompts: [SmartMaskPrompt] = [],
        source: URL,
        grade: Grade,
        sourceTime: Double? = nil
    ) async throws -> SmartMatteResult {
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
        let fp = SourceFingerprint(source).map { String(describing: $0) } ?? source.standardizedFileURL.path
        let timeTag = input.frameTime.map { String(Int64(($0 * 1000.0).rounded())) } ?? "still"
        let key = "\(fp)|\(inputProfile.rawValue)|\(grade.geometry.rawLensCorrection ? 1 : 0)|\(timeTag)"
        return try await samProvider.previewMatte(
            hoverPoint: hoverPoint,
            existingPrompts: existingPrompts,
            image: input.image,
            imageCacheKey: key
        )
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
        try await SmartMaskTracker.track(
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

    /// Looks up an existing cached `.lmask` track handle for `config` on `source`.
    package func cachedTrack(for config: SmartMaskConfig, source: URL, grade: Grade) async -> MaskTrackHandle? {
        guard let cache else { return nil }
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
        let prepared = try await buildCacheKey(for: config, source: source, grade: grade)
        let digest = prepared.key.digest

        let trackHandle: MaskTrackHandle? = if prepared.isVideo, let cache {
            await SmartMaskTracker.anyCachedTrack(
                config: config, source: source, grade: grade,
                cache: cache, visionProvider: provider, samProvider: samProvider
            )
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

        if var existing = inFlight[digest] {
            existing.waiters += 1
            inFlight[digest] = existing
            let matte = try await awaitInFlight(digest: digest, entryID: existing.id, task: existing.task)
            recordComputedMatte(matte, prepared: prepared, source: source, generation: snapshot?.generation)
            return (attachingTrack(matte), false)
        }

        let provider = self.provider
        let samProvider = self.samProvider
        let imageIOProvider = self.imageIOProvider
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
        let useCameraAuxiliary = prepared.useCameraAuxiliary
        let fingerprintDesc = prepared.fingerprint.map { String(describing: $0) } ?? source.standardizedFileURL.path

        let task = Task.detached(priority: .userInitiated) { () throws -> SmartMatte in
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
                    result = try provider.matte(kind: kind, instances: normalizedInstances, image: input.image)
                }
            } else if kind.isCameraAuxiliary {
                let empty = try SmartMatteResult.empty(width: input.image.width, height: input.image.height, instanceCount: 0)
                result = SmartMatteResult(image: empty.image, instanceCount: 0, coverage: 0, isEmpty: true, origin: .cameraAuxiliary)
            } else if kind == .click {
                let timeTag = input.frameTime.map { String(Int64(($0 * 1000.0).rounded())) } ?? "still"
                let imageKey = "\(fingerprintDesc)|\(inputProfile.rawValue)|\(lensCorrection ? 1 : 0)|\(timeTag)"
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
                    return try await samProvider.matte(prompts: prompts, image: input.image, imageCacheKey: imageKey)
                }
            } else {
                result = try provider.matte(kind: kind, instances: normalizedInstances, image: input.image)
            }
            return SmartMatte(
                key: digest,
                image: result.image,
                instanceCount: result.instanceCount,
                coverage: result.coverage,
                frameTime: input.frameTime,
                isEmpty: result.isEmpty,
                modelID: resolvedModelID,
                origin: result.origin
            )
        }

        let entryID = UUID()
        inFlight[digest] = InFlightEntry(id: entryID, task: task, waiters: 1)

        let matte = try await awaitInFlight(digest: digest, entryID: entryID, task: task)
        recordComputedMatte(matte, prepared: prepared, source: source, generation: snapshot?.generation)
        return (attachingTrack(matte), false)
    }

    private func awaitInFlight(digest: String, entryID: UUID, task: Task<SmartMatte, Error>) async throws -> SmartMatte {
        let released = OSAllocatedUnfairLock(initialState: false)
        func claimRelease() -> Bool {
            released.withLock { already in
                if already { return false }
                already = true
                return true
            }
        }
        do {
            let matte = try await withTaskCancellationHandler {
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
            return matte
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
            await SmartMaskTracker.anyCachedTrack(
                config: config, source: source, grade: grade,
                cache: cache, visionProvider: provider, samProvider: samProvider
            )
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
        for layer in resolved.styleLayers where layer.enabled && layer.mask == .smart && layer.hasActiveContent {
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
            guard strength > 0, let config = layer.smartMask, config.kind.isSupported else { continue }
            if config.kind == .click && config.prompts.isEmpty { continue }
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
        } else if config.kind == .click {
            modelID = samProvider.modelID
            modelVersion = await samProvider.modelVersion()
        } else {
            modelID = provider.modelID(kind: config.kind, instances: instances)
            modelVersion = provider.modelVersion(kind: config.kind, instances: instances)
        }

        let canonicalPrompts = config.identity.prompts
        let parameters = CacheParameters(
            kind: config.kind.rawValue,
            instances: instances,
            prompts: canonicalPrompts.isEmpty ? nil : canonicalPrompts,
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

    /// Canonical analysis image: oriented, uncropped, neutral display rendering, at most 1024 px long edge,
    /// rendered to an 8-bit sRGB CGImage on the fixed `analysisContext`.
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

        guard let cgImage = analysisContext.createCGImage(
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
