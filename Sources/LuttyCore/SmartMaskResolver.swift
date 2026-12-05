import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Resolves and caches smart-mask mattes for both preview and export.
/// Lookup order: memory NSCache -> persistent `AnalysisCache` -> injected `SmartMatteProvider`.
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
    private let cache: AnalysisCache?
    private let memoryCache: NSCache<NSString, SmartMatte>
    private var inFlight: [String: InFlightEntry] = [:]

    package init(provider: any SmartMatteProvider = VisionMatteProvider(), cache: AnalysisCache? = .shared) {
        self.provider = provider
        self.cache = cache
        let mem = NSCache<NSString, SmartMatte>()
        mem.totalCostLimit = 32 * 1024 * 1024
        mem.countLimit = 48
        self.memoryCache = mem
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
        let prepared = try await buildCacheKey(for: config, source: source, grade: grade)
        let digest = prepared.key.digest

        if let memHit = memoryCache.object(forKey: digest as NSString) {
            return (memHit, true)
        }

        let snapshot = try? cache?.get([prepared.key])
        if let data = snapshot?.hits[prepared.key],
           let decoded = Self.decodePayload(data, key: digest, modelID: prepared.modelID) {
            storeInMemory(decoded)
            return (decoded, true)
        }

        if var existing = inFlight[digest] {
            existing.waiters += 1
            inFlight[digest] = existing
            let matte = try await awaitInFlight(digest: digest, entryID: existing.id, task: existing.task)
            recordComputedMatte(matte, prepared: prepared, source: source, generation: snapshot?.generation)
            return (matte, false)
        }

        let provider = self.provider
        let inputProfile = prepared.input
        let lensCorrection = grade.geometry.rawLensCorrection
        let frameTime = prepared.frameTime
        let isVideo = prepared.isVideo
        let modelID = prepared.modelID
        let normalizedInstances = prepared.instances
        let kind = config.kind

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
            let result = try provider.matte(kind: kind, instances: normalizedInstances, image: input.image)
            return SmartMatte(
                key: digest,
                image: result.image,
                instanceCount: result.instanceCount,
                coverage: result.coverage,
                frameTime: input.frameTime,
                isEmpty: result.isEmpty,
                modelID: modelID
            )
        }

        let entryID = UUID()
        inFlight[digest] = InFlightEntry(id: entryID, task: task, waiters: 1)

        let matte = try await awaitInFlight(digest: digest, entryID: entryID, task: task)
        recordComputedMatte(matte, prepared: prepared, source: source, generation: snapshot?.generation)
        return (matte, false)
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

    /// Read-only lookup: returns a cached matte from memory or `AnalysisCache` without running inference.
    public func cachedMatte(for config: SmartMaskConfig, source: URL, grade: Grade) async -> SmartMatte? {
        guard config.kind.isSupported,
              let prepared = try? await buildCacheKey(for: config, source: source, grade: grade) else {
            return nil
        }
        let digest = prepared.key.digest
        if let memHit = memoryCache.object(forKey: digest as NSString) {
            return memHit
        }
        guard let snapshot = try? cache?.get([prepared.key]),
              let data = snapshot.hits[prepared.key],
              let decoded = Self.decodePayload(data, key: digest, modelID: prepared.modelID) else {
            return nil
        }
        storeInMemory(decoded)
        return decoded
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
            let identity = config.identity
            guard active.contains(identity), resolvedIdentities.insert(identity).inserted else { continue }
            let prepared = try await buildCacheKey(for: config, source: source, grade: resolved)
            if let existing = resolved.smartMattes.matte(for: config), existing.key == prepared.key.digest {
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
        let isVideo: Bool
    }

    private func buildCacheKey(for config: SmartMaskConfig, source: URL, grade: Grade) async throws -> PreparedKey {
        let isVideo = GradeEngine.isVideo(source)
        let input = grade.input.supported(for: source)
        let instances = config.identity.instances
        let frameTime: Double?
        if isVideo {
            if let explicit = config.sourceTime, explicit.isFinite, explicit >= 0 {
                frameTime = explicit
            } else if grade.timeline.changesPlayback {
                let info = try await GradeEngine.videoInfo(source)
                let segments = grade.timeline.segments(sourceDuration: info.duration)
                frameTime = segments.first(where: { !$0.isGap })?.sourceStart ?? 0
            } else {
                frameTime = 0
            }
        } else {
            frameTime = nil
        }

        let frameMilliseconds: Int64? = frameTime.map { Int64(($0 * 1000.0).rounded()) }
        let modelID = provider.modelID(kind: config.kind, instances: instances)
        let modelVersion = provider.modelVersion(kind: config.kind, instances: instances)
        let parameters = CacheParameters(
            kind: config.kind.rawValue,
            instances: instances,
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
            isVideo: isVideo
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
            modelID: modelID
        )
    }
}
