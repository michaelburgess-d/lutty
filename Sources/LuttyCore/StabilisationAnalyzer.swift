import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import simd
import Vision
#if LUTTY_HAS_VT_FRAME_PROCESSOR
import VideoToolbox
#endif

/// Off-main-actor on-device motion analyzer using Apple Vision homographic registration
/// (with translational fallback) and optional horizontal-strip optical flow for rolling shutter.
/// Persists compact `StabilisationMotionTrack` artifacts through `AnalysisCache` / `AnalysisArtifactStore`.
public actor StabilisationAnalyzer {
    public static let shared = StabilisationAnalyzer()
    @TaskLocal public static var override: StabilisationAnalyzer?

    public static let featureID = "stabilisation.motion"
    public static let modelID = "apple.vision.registration"
    public static let modelVersion = "1"
    public static let analyzerVersion = 1
    public static let workingLongEdge = 640
    public static let rollingShutterStripCount = 8
    private static let schemaVersion = 1
    private static let memoryCacheLimit = 16

    public struct AnalysisResult: Sendable {
        public let track: StabilisationMotionTrack
        public let cached: Bool
        public let elapsedMilliseconds: Double

        public init(track: StabilisationMotionTrack, cached: Bool, elapsedMilliseconds: Double) {
            self.track = track
            self.cached = cached
            self.elapsedMilliseconds = elapsedMilliseconds
        }
    }

    private struct CacheParameters: Encodable {
        let analyzerVersion: Int
        let workingLongEdge: Int
        let includeRollingShutter: Bool
        let stripCount: Int
    }

    private struct SchedulerKeyParameters: Encodable {
        let analyzerVersion: Int
        let workingLongEdge: Int
        let includeRollingShutter: Bool
        let stripCount: Int
        let requestID: UInt64
    }

    private final class ProgressHub: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[UUID: @Sendable (Double) async -> Void]>(initialState: [:])

        func add(id: UUID, handler: (@Sendable (Double) async -> Void)?) {
            guard let handler else { return }
            lock.withLock { $0[id] = handler }
        }

        func remove(id: UUID) {
            _ = lock.withLock { $0.removeValue(forKey: id) }
        }

        func broadcast(_ fraction: Double) async {
            let handlers = lock.withLock { Array($0.values) }
            for handler in handlers {
                await handler(fraction)
            }
        }
    }

    private final class CheckpointHub: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[UUID: @Sendable () async throws -> Void]>(initialState: [:])

        func add(id: UUID, handler: (@Sendable () async throws -> Void)?) {
            guard let handler else { return }
            lock.withLock { $0[id] = handler }
        }

        func remove(id: UUID) {
            _ = lock.withLock { $0.removeValue(forKey: id) }
        }

        func checkpoint() async throws {
            let handlers = lock.withLock { Array($0) }
            for (id, handler) in handlers {
                do {
                    try await handler()
                } catch is CancellationError {
                    // Only abort the shared analysis task when the shared task itself is cancelled
                    // (all waiters gone); a single waiter cancelling must not abort other waiters.
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    remove(id: id)
                }
            }
        }
    }

    private struct InFlightEntry {
        let id: UUID
        let generation: UInt64
        let task: Task<StabilisationMotionTrack, Error>
        let progressHub: ProgressHub
        let checkpointHub: CheckpointHub
        var waiters: Int
    }

    private let cache: AnalysisCache?
    private var memoryCache: [String: StabilisationMotionTrack] = [:]
    private var memoryOrder: [String] = []
    private var inFlight: [String: InFlightEntry] = [:]
    private var digestGeneration: [String: UInt64] = [:]

    package init(cache: AnalysisCache? = .shared) {
        self.cache = cache
    }

    /// Clears in-memory cached motion tracks (called when the user empties the analysis cache).
    public func clearMemoryCache() {
        memoryCache.removeAll()
        memoryOrder.removeAll()
        for key in digestGeneration.keys {
            digestGeneration[key, default: 0] &+= 1
        }
    }

    /// Read-only lookup: returns a cached motion track from memory or `AnalysisCache` without running Vision.
    /// Runs `AnalysisCache` disk I/O off the actor in `Task.detached`.
    public func cachedTrack(for source: URL, includeRollingShutter: Bool = false) async -> StabilisationMotionTrack? {
        let keysToCheck: [AnalysisCacheKey]
        if includeRollingShutter {
            guard let key = try? Self.cacheKey(for: source, includeRollingShutter: true) else { return nil }
            keysToCheck = [key]
        } else {
            let exact = try? Self.cacheKey(for: source, includeRollingShutter: false)
            let withRS = try? Self.cacheKey(for: source, includeRollingShutter: true)
            keysToCheck = [exact, withRS].compactMap { $0 }
        }
        for key in keysToCheck {
            if let mem = memoryCache[key.digest] {
                return mem
            }
        }
        guard let cache else { return nil }
        let matched: (digest: String, track: StabilisationMotionTrack)? = await Task.detached(priority: .userInitiated) {
            for key in keysToCheck {
                if let disk = Self.readTrackFromDiskCache(for: key, cache: cache) {
                    return (key.digest, disk)
                }
            }
            return nil
        }.value
        if let matched {
            storeInMemory(matched.track, digest: matched.digest)
            return matched.track
        }
        return nil
    }

    /// Analyzes or loads the per-frame motion trajectory for `source`.
    /// Shares in-flight work across concurrent callers and cancels underlying decode when all waiters cancel.
    public func analyze(
        source: URL,
        includeRollingShutter: Bool = false,
        force: Bool = false,
        progress: (@Sendable (Double) async -> Void)? = nil,
        checkpoint: (@Sendable () async throws -> Void)? = nil
    ) async throws -> AnalysisResult {
        try Task.checkCancellation()
        guard GradeEngine.isVideo(source) else {
            throw StabilisationError.requiresVideo
        }

        let started = ContinuousClock.now
        guard let fingerprint = SourceFingerprint(source) else {
            throw StabilisationError.missingSource(source.lastPathComponent)
        }
        let key = try Self.cacheKey(for: fingerprint, includeRollingShutter: includeRollingShutter)
        let digest = key.digest

        if !force {
            if let cached = await cachedTrack(for: source, includeRollingShutter: includeRollingShutter) {
                await progress?(1.0)
                let elapsed = Self.milliseconds(since: started)
                return AnalysisResult(track: cached, cached: true, elapsedMilliseconds: elapsed)
            }
        } else {
            memoryCache.removeValue(forKey: digest)
            memoryOrder.removeAll { $0 == digest }
            digestGeneration[digest, default: 0] &+= 1
            if let superseded = inFlight.removeValue(forKey: digest) {
                superseded.task.cancel()
            }
        }

        let waiterID = UUID()
        if !force, var existing = inFlight[digest] {
            existing.waiters += 1
            existing.progressHub.add(id: waiterID, handler: progress)
            existing.checkpointHub.add(id: waiterID, handler: checkpoint)
            inFlight[digest] = existing
            let track = try await awaitInFlight(
                digest: digest,
                entryID: existing.id,
                waiterID: waiterID,
                progressHub: existing.progressHub,
                checkpointHub: existing.checkpointHub,
                task: existing.task
            )
            let elapsed = Self.milliseconds(since: started)
            return AnalysisResult(track: track, cached: false, elapsedMilliseconds: elapsed)
        }

        let progressHub = ProgressHub()
        progressHub.add(id: waiterID, handler: progress)
        let checkpointHub = CheckpointHub()
        checkpointHub.add(id: waiterID, handler: checkpoint)
        let entryID = UUID()
        let generation = digestGeneration[digest, default: 0]
        let cacheToUse = self.cache

        let task = Task.detached(priority: .userInitiated) { [weak self] () throws -> StabilisationMotionTrack in
            let track = try await Self.analyzeUncached(
                source: source,
                includeRollingShutter: includeRollingShutter,
                progress: { fraction in
                    await progressHub.broadcast(fraction)
                },
                checkpoint: {
                    try await checkpointHub.checkpoint()
                }
            )
            // Persist inside the shared completion path before returning to ANY waiter so
            // cancelling Caller 1 never drops memory/disk cache persistence for Caller 2.
            let stillCurrent = await self?.isCurrentGeneration(generation, for: digest) ?? true
            if stillCurrent, SourceFingerprint(source) == fingerprint {
                if let cacheToUse {
                    Self.writeTrackToDiskCache(track, for: key, cache: cacheToUse)
                }
                await self?.finishInFlightSuccess(
                    track: track,
                    digest: digest,
                    entryID: entryID,
                    generation: generation
                )
            } else {
                await self?.clearInFlightIfMatching(digest: digest, entryID: entryID)
            }
            return track
        }
        inFlight[digest] = InFlightEntry(
            id: entryID,
            generation: generation,
            task: task,
            progressHub: progressHub,
            checkpointHub: checkpointHub,
            waiters: 1
        )

        let track = try await awaitInFlight(
            digest: digest,
            entryID: entryID,
            waiterID: waiterID,
            progressHub: progressHub,
            checkpointHub: checkpointHub,
            task: task
        )
        let elapsed = Self.milliseconds(since: started)
        return AnalysisResult(track: track, cached: false, elapsedMilliseconds: elapsed)
    }

    private func isCurrentGeneration(_ generation: UInt64, for digest: String) -> Bool {
        digestGeneration[digest, default: 0] == generation
    }

    private func finishInFlightSuccess(
        track: StabilisationMotionTrack,
        digest: String,
        entryID: UUID,
        generation: UInt64
    ) {
        if digestGeneration[digest, default: 0] == generation {
            storeInMemory(track, digest: digest)
        }
        if inFlight[digest]?.id == entryID {
            inFlight[digest] = nil
        }
    }

    private func clearInFlightIfMatching(digest: String, entryID: UUID) {
        if inFlight[digest]?.id == entryID {
            inFlight[digest] = nil
        }
    }

    private func awaitInFlight(
        digest: String,
        entryID: UUID,
        waiterID: UUID,
        progressHub: ProgressHub,
        checkpointHub: CheckpointHub,
        task: Task<StabilisationMotionTrack, Error>
    ) async throws -> StabilisationMotionTrack {
        let released = OSAllocatedUnfairLock(initialState: false)
        func claimRelease() -> Bool {
            released.withLock { already in
                if already { return false }
                already = true
                return true
            }
        }
        do {
            let track = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                progressHub.remove(id: waiterID)
                checkpointHub.remove(id: waiterID)
                if claimRelease() {
                    Task { await self.releaseWaiter(digest: digest, entryID: entryID) }
                }
            }
            progressHub.remove(id: waiterID)
            checkpointHub.remove(id: waiterID)
            if claimRelease() {
                releaseWaiter(digest: digest, entryID: entryID)
            }
            try Task.checkCancellation()
            return track
        } catch {
            progressHub.remove(id: waiterID)
            checkpointHub.remove(id: waiterID)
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

    // MARK: - Cache Helpers

    package static func cacheKey(for source: URL, includeRollingShutter: Bool) throws -> AnalysisCacheKey {
        guard let fingerprint = SourceFingerprint(source) else {
            throw StabilisationError.missingSource(source.lastPathComponent)
        }
        return try cacheKey(for: fingerprint, includeRollingShutter: includeRollingShutter)
    }

    /// Unique per-submission key for `AnalysisScheduler` so rapid clip switches and forced
    /// re-analyses never coalesce onto a cancelling scheduler entry.
    package static func schedulerKey(
        for source: URL,
        includeRollingShutter: Bool,
        requestID: UInt64
    ) throws -> AnalysisCacheKey {
        guard let fingerprint = SourceFingerprint(source) else {
            throw StabilisationError.missingSource(source.lastPathComponent)
        }
        let params = SchedulerKeyParameters(
            analyzerVersion: analyzerVersion,
            workingLongEdge: workingLongEdge,
            includeRollingShutter: includeRollingShutter,
            stripCount: rollingShutterStripCount,
            requestID: requestID
        )
        return try AnalysisCacheKey(
            source: fingerprint,
            featureID: featureID,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: schemaVersion
        )
    }

    package static func cacheKey(
        for fingerprint: SourceFingerprint,
        includeRollingShutter: Bool
    ) throws -> AnalysisCacheKey {
        let params = CacheParameters(
            analyzerVersion: analyzerVersion,
            workingLongEdge: workingLongEdge,
            includeRollingShutter: includeRollingShutter,
            stripCount: rollingShutterStripCount
        )
        return try AnalysisCacheKey(
            source: fingerprint,
            featureID: featureID,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: schemaVersion
        )
    }

    private func storeInMemory(_ track: StabilisationMotionTrack, digest: String) {
        memoryCache[digest] = track
        memoryOrder.removeAll { $0 == digest }
        memoryOrder.append(digest)
        while memoryOrder.count > Self.memoryCacheLimit {
            let oldest = memoryOrder.removeFirst()
            memoryCache.removeValue(forKey: oldest)
        }
    }

    private static func readTrackFromDiskCache(
        for key: AnalysisCacheKey,
        cache: AnalysisCache
    ) -> StabilisationMotionTrack? {
        guard let lease = try? cache.openArtifact(for: key) else { return nil }
        defer { lease.release() }
        guard let data = try? lease.mappedData(),
              let track = try? PropertyListDecoder().decode(StabilisationMotionTrack.self, from: data),
              track.schemaVersion == StabilisationMotionTrack.currentSchemaVersion,
              track.frameCount == track.deltas.count else {
            return nil
        }
        return track
    }

    private static func writeTrackToDiskCache(
        _ track: StabilisationMotionTrack,
        for key: AnalysisCacheKey,
        cache: AnalysisCache
    ) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(track) else { return }
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "lutty-stab-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        do {
            try data.write(to: tempURL, options: .atomic)
            let lease = try cache.putArtifact(fromFile: tempURL, for: key)
            lease.release()
        } catch {
            // Cache persistence is best-effort; in-memory track remains valid.
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }

    // MARK: - Sequential Decode & Vision Registration

    private static func analyzeUncached(
        source: URL,
        includeRollingShutter: Bool,
        progress: (@Sendable (Double) async -> Void)?,
        checkpoint: (@Sendable () async throws -> Void)?
    ) async throws -> StabilisationMotionTrack {
        try Task.checkCancellation()
        let prepared = try await MediaFormats.prepareVideoWithWarnings(source)
        let asset = prepared.makeAsset()
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw StabilisationError.emptyVideo
        }
        let (naturalSize, preferredTransform, duration) = try await track.load(
            .naturalSize, .preferredTransform, .timeRange
        )
        let assetDuration = try await asset.load(.duration)
        let resolvedDuration = assetDuration.isNumeric && assetDuration > .zero ? assetDuration : duration.duration
        let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
        let sourceDimensions = geometry.bounds.size
        guard sourceDimensions.width > 0, sourceDimensions.height > 0 else {
            throw StabilisationError.emptyVideo
        }

        let longEdge = max(sourceDimensions.width, sourceDimensions.height)
        let downscale = min(1.0, CGFloat(workingLongEdge) / longEdge)
        let workWidth = max(16, Int((sourceDimensions.width * downscale).rounded()))
        let workHeight = max(16, Int((sourceDimensions.height * downscale).rounded()))

        guard let workBufferA = makeWorkPixelBuffer(width: workWidth, height: workHeight),
              let workBufferB = makeWorkPixelBuffer(width: workWidth, height: workHeight) else {
            throw LuttyError.message("Could not allocate working buffers for motion analysis.")
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            throw LuttyError.message("Could not configure video reader for motion analysis.")
        }
        reader.add(trackOutput)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start video decoding for motion analysis.")
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let context = CIContext(options: [
            .workingColorSpace: GradeEngine.rec709,
            .cacheIntermediates: false,
        ])
        let totalSeconds = max(1e-3, resolvedDuration.seconds)

        var frameTimestamps: [StabilisationMotionTrack.RationalTime] = []
        var deltas: [StabilisationMotionTrack.FrameMotionDelta] = []
        var shearSlopes: [Float]? = includeRollingShutter ? [] : nil
        var sceneCuts: [Int] = []
        var reliableTransitions = 0
        var nonCutTransitions = 0

        var previousBuffer: CVPixelBuffer? = nil
        var previousPTS: CMTime = .zero
        var useBufferA = true
        var previousLuma: [UInt8] = []
        var lastReportedProgress = -1.0

        #if LUTTY_HAS_VT_FRAME_PROCESSOR
        let vtSession = includeRollingShutter ? VTOpticalFlowSession(width: workWidth, height: workHeight) : nil
        defer { vtSession?.end() }
        #endif

        await progress?(0.0)

        while true {
            try Task.checkCancellation()
            if let checkpoint {
                try await checkpoint()
            }

            var decodedTime: CMTime? = nil
            var decodedCurrent: CVPixelBuffer? = nil
            var currentLuma: [UInt8] = []

            let gotSample: Bool = autoreleasepool {
                guard let sample = trackOutput.copyNextSampleBuffer() else { return false }
                let pts = sample.presentationTimeStamp
                guard pts.isNumeric, let pixelBuffer = sample.imageBuffer else { return true }
                let targetBuffer = useBufferA ? workBufferA : workBufferB
                renderNormalizedWorkFrame(
                    from: pixelBuffer,
                    geometry: geometry,
                    into: targetBuffer,
                    workWidth: workWidth,
                    workHeight: workHeight,
                    context: context
                )
                decodedTime = pts
                decodedCurrent = targetBuffer
                currentLuma = sampleSubsampledLuma(from: targetBuffer)
                return true
            }

            if !gotSample { break }
            guard let pts = decodedTime, let currentBuffer = decodedCurrent else { continue }

            let frameIndex = frameTimestamps.count
            frameTimestamps.append(.init(pts))

            if let prev = previousBuffer {
                let lumaMAD = computeLumaMAD(previousLuma, currentLuma)
                var delta: StabilisationMotionTrack.FrameMotionDelta = .identity
                var shear: Float = 0

                autoreleasepool {
                    delta = registerPair(
                        previous: prev,
                        current: currentBuffer,
                        sourceDimensions: sourceDimensions
                    )
                    if includeRollingShutter {
                        #if LUTTY_HAS_VT_FRAME_PROCESSOR
                        if let vtShear = vtSession?.measureShear(
                            previous: prev,
                            previousPTS: previousPTS,
                            current: currentBuffer,
                            currentPTS: pts,
                            sourceDimensions: sourceDimensions
                        ) {
                            shear = vtShear
                        } else {
                            shear = measureRollingShutterShearVision(
                                previous: prev,
                                current: currentBuffer,
                                sourceDimensions: sourceDimensions
                            )
                        }
                        #else
                        shear = measureRollingShutterShear(
                            previous: prev,
                            current: currentBuffer,
                            sourceDimensions: sourceDimensions
                        )
                        #endif
                    }
                }

                // Hard scene-cut detection: large luma jump alone or moderate luma jump + failed/spiked registration.
                let diag = hypot(Double(sourceDimensions.width), Double(sourceDimensions.height))
                let shiftFraction = hypot(delta.dx, delta.dy) / max(1.0, diag)
                let isHardCut = lumaMAD > 0.38
                    || (lumaMAD > 0.22 && (delta.confidence == 0 || shiftFraction > 0.18 || abs(delta.dAngle) > 0.28))

                if isHardCut {
                    sceneCuts.append(frameIndex)
                    deltas.append(.init(
                        matrix: matrix_identity_double3x3,
                        dx: 0,
                        dy: 0,
                        dAngle: 0,
                        dLogScale: 0,
                        confidence: 0,
                        isTranslationalFallback: false,
                        isSceneCut: true
                    ))
                    shearSlopes?.append(0)
                } else {
                    nonCutTransitions += 1
                    if delta.confidence > 0 {
                        reliableTransitions += 1
                    }
                    deltas.append(delta)
                    shearSlopes?.append(shear)
                }
            } else {
                deltas.append(.identity)
                shearSlopes?.append(0)
            }

            previousBuffer = currentBuffer
            previousPTS = pts
            previousLuma = currentLuma
            useBufferA.toggle()

            if let progress {
                let fraction = min(0.99, max(0.0, pts.seconds / totalSeconds))
                if fraction - lastReportedProgress >= 0.02 {
                    lastReportedProgress = fraction
                    await progress(fraction)
                }
            }
        }

        if let error = reader.error {
            throw error
        }
        guard !frameTimestamps.isEmpty else {
            throw StabilisationError.emptyVideo
        }

        let reliableRatio: Double
        if frameTimestamps.count <= 1 {
            reliableRatio = 1.0
        } else if nonCutTransitions == 0 {
            reliableRatio = 0.0
        } else {
            reliableRatio = Double(reliableTransitions) / Double(nonCutTransitions)
        }

        if frameTimestamps.count >= 3 && reliableRatio < 0.40 {
            throw StabilisationError.unreliableMotion(reliableRatio: reliableRatio)
        }

        await progress?(1.0)

        return StabilisationMotionTrack(
            schemaVersion: StabilisationMotionTrack.currentSchemaVersion,
            sourceDimensions: sourceDimensions,
            sourceDuration: .init(resolvedDuration),
            frameTimestamps: frameTimestamps,
            deltas: deltas,
            shearSlopes: shearSlopes,
            sceneCuts: sceneCuts,
            reliableFrameRatio: reliableRatio
        )
    }

    // MARK: - Pairwise Vision Registration & Rolling-Shutter Strip Flow (Testable Helpers)

    /// Registers `previous` (frame `i-1`) to `current` (frame `i`), returning a `FrameMotionDelta`
    /// whose matrix `Delta` maps oriented source pixel coordinates of `previous` into `current`
    /// (`p_curr = Delta * p_prev`, lower-left y-up).
    package static func registerPair(
        previous: CVPixelBuffer,
        current: CVPixelBuffer,
        sourceDimensions: CGSize
    ) -> StabilisationMotionTrack.FrameMotionDelta {
        let workW = Double(CVPixelBufferGetWidth(current))
        let workH = Double(CVPixelBufferGetHeight(current))
        guard workW > 0, workH > 0, sourceDimensions.width > 0, sourceDimensions.height > 0 else {
            return .init(matrix: matrix_identity_double3x3, dx: 0, dy: 0, dAngle: 0, dLogScale: 0, confidence: 0)
        }
        let workExtent = CGRect(x: 0, y: 0, width: workW, height: workH)
        let sx = Double(sourceDimensions.width) / workW
        let sy = Double(sourceDimensions.height) / workH
        let scaleUp = StabilisationMath.scale(sx, sy)
        let scaleDown = StabilisationMath.scale(1.0 / sx, 1.0 / sy)

        // Primary: VNHomographicImageRegistrationRequest.
        // Vision's warpTransform aligns targetedCVPixelBuffer (floating) -> handler (reference).
        // Passing `previous` as floating and `current` as reference yields `previous -> current` directly.
        let homographic = VNHomographicImageRegistrationRequest(targetedCVPixelBuffer: previous)
        let handler = VNImageRequestHandler(cvPixelBuffer: current, orientation: .up, options: [:])
        if (try? handler.perform([homographic])) != nil,
           let observation = homographic.results?.first as? VNImageHomographicAlignmentObservation {
            let f = observation.warpTransform
            let hWork = simd_double3x3(
                SIMD3(Double(f.columns.0.x), Double(f.columns.0.y), Double(f.columns.0.z)),
                SIMD3(Double(f.columns.1.x), Double(f.columns.1.y), Double(f.columns.1.z)),
                SIMD3(Double(f.columns.2.x), Double(f.columns.2.y), Double(f.columns.2.z))
            )
            if StabilisationMath.isWellConditioned(
                hWork,
                in: workExtent,
                detRange: 0.6...1.6,
                minW: 0.2,
                maxCornerShiftFraction: 0.35
            ) {
                let isNearIdentity = abs(hWork.columns.0.x - 1) < 1e-4
                    && abs(hWork.columns.1.y - 1) < 1e-4
                    && abs(hWork.columns.1.x) < 1e-4
                    && abs(hWork.columns.0.y) < 1e-4
                    && abs(hWork.columns.2.x) < 1e-3
                    && abs(hWork.columns.2.y) < 1e-3
                    && abs(hWork.columns.0.z) < 1e-5
                    && abs(hWork.columns.1.z) < 1e-5
                // Vision's homographic request can emit an identity matrix with confidence 1.0
                // when feature matching fails on unalignable/noisy frames. Verify identity against
                // the actual pixels before accepting it so translational fallback or failure runs.
                if !isNearIdentity || verifyIdentityAlignment(previous: previous, current: current) {
                    let hFull = StabilisationMath.normalizedHomography(scaleUp * hWork * scaleDown)
                    return .fromHomography(
                        hFull,
                        sourceDimensions: sourceDimensions,
                        confidence: max(0.1, observation.confidence),
                        isTranslationalFallback: false,
                        isSceneCut: false
                    )
                }
            }
        }

        // Fallback: VNTranslationalImageRegistrationRequest.
        // Passing `previous` as floating and `current` as reference yields `previous -> current` directly.
        let translational = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: previous)
        let transHandler = VNImageRequestHandler(cvPixelBuffer: current, orientation: .up, options: [:])
        if (try? transHandler.perform([translational])) != nil,
           let observation = translational.results?.first as? VNImageTranslationAlignmentObservation {
            let t = observation.alignmentTransform
            let diag = hypot(workW, workH)
            if t.tx.isFinite, t.ty.isFinite, hypot(Double(t.tx), Double(t.ty)) <= 0.35 * diag,
               verifyTranslationalAlignment(previous: previous, current: current, dx: Double(t.tx), dy: Double(t.ty)) {
                let txFull = Double(t.tx) * sx
                let tyFull = Double(t.ty) * sy
                let hFull = StabilisationMath.translation(txFull, tyFull)
                return .init(
                    matrix: hFull,
                    dx: txFull,
                    dy: tyFull,
                    dAngle: 0,
                    dLogScale: 0,
                    confidence: max(0.1, observation.confidence * 0.7),
                    isTranslationalFallback: true,
                    isSceneCut: false
                )
            }
        }

        return .init(
            matrix: matrix_identity_double3x3,
            dx: 0,
            dy: 0,
            dAngle: 0,
            dLogScale: 0,
            confidence: 0,
            isTranslationalFallback: false,
            isSceneCut: false
        )
    }

    /// Estimates pairwise horizontal rolling-shutter shear slope delta `dAlpha` (in full-source pixels
    /// per unit normalized y-up height `y_norm in [-0.5, +0.5]`) between `previous` and `current`.
    package static func measureRollingShutterShear(
        previous: CVPixelBuffer,
        current: CVPixelBuffer,
        sourceDimensions: CGSize,
        previousPTS: CMTime = .zero,
        currentPTS: CMTime = CMTime(value: 1, timescale: 30)
    ) -> Float {
        let workW = Double(CVPixelBufferGetWidth(current))
        let workH = Double(CVPixelBufferGetHeight(current))
        guard workW >= 16, workH >= 16, sourceDimensions.width > 0 else { return 0 }

        #if LUTTY_HAS_VT_FRAME_PROCESSOR
        if let session = VTOpticalFlowSession(width: Int(workW), height: Int(workH)) {
            defer { session.end() }
            if let vtShear = session.measureShear(
                previous: previous,
                previousPTS: previousPTS,
                current: current,
                currentPTS: currentPTS,
                sourceDimensions: sourceDimensions
            ) {
                return vtShear
            }
        }
        #endif

        return measureRollingShutterShearVision(
            previous: previous,
            current: current,
            sourceDimensions: sourceDimensions
        )
    }

    #if LUTTY_HAS_VT_FRAME_PROCESSOR
    /// Reusable VideoToolbox optical-flow session hoisted across all frames of `analyzeUncached`.
    private final class VTOpticalFlowSession {
        private let processor: AnyObject
        private let forwardFlow: CVPixelBuffer
        private let backwardFlow: CVPixelBuffer
        private var ended = false

        init?(width: Int, height: Int) {
            guard #available(macOS 15.4, *) else { return nil }
            #if LUTTY_HAS_MACOS26_ML
            guard VTOpticalFlowConfiguration.isSupported else { return nil }
            #else
            guard VTOpticalFlowConfiguration.processorSupported else { return nil }
            #endif
            guard let config = VTOpticalFlowConfiguration(
                frameWidth: width,
                frameHeight: height,
                qualityPrioritization: .normal,
                revision: .revision1
            ) else {
                return nil
            }
            let dstAttrs = config.destinationPixelBufferAttributes
            guard let fwd = StabilisationAnalyzer.makeOpticalFlowBuffer(width: width, height: height, attributes: dstAttrs),
                  let bwd = StabilisationAnalyzer.makeOpticalFlowBuffer(width: width, height: height, attributes: dstAttrs) else {
                return nil
            }
            let proc = VTFrameProcessor()
            do {
                try proc.startSession(configuration: config)
            } catch {
                return nil
            }
            self.processor = proc
            self.forwardFlow = fwd
            self.backwardFlow = bwd
        }

        func measureShear(
            previous: CVPixelBuffer,
            previousPTS: CMTime,
            current: CVPixelBuffer,
            currentPTS: CMTime,
            sourceDimensions: CGSize
        ) -> Float? {
            guard #available(macOS 15.4, *), !ended, let proc = processor as? VTFrameProcessor else { return nil }
            let srcPTS = previousPTS.isNumeric ? previousPTS : .zero
            let nextPTS = currentPTS.isNumeric && currentPTS > srcPTS
                ? currentPTS
                : CMTimeAdd(srcPTS, CMTime(value: 1, timescale: 30))
            guard let srcFrame = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: srcPTS),
                  let nextFrame = VTFrameProcessorFrame(buffer: current, presentationTimeStamp: nextPTS),
                  let dstFlow = VTFrameProcessorOpticalFlow(forwardFlow: forwardFlow, backwardFlow: backwardFlow),
                  let params = VTOpticalFlowParameters(
                      sourceFrame: srcFrame,
                      nextFrame: nextFrame,
                      submissionMode: .sequential,
                      destinationOpticalFlow: dstFlow
                  ) else {
                return nil
            }
            do {
                try proc.process(parameters: params)
                let flowW = Double(CVPixelBufferGetWidth(forwardFlow))
                guard flowW > 0 else { return nil }
                let sx = Double(sourceDimensions.width) / flowW
                return StabilisationAnalyzer.fitHorizontalShearFromFlowBuffer(
                    forwardFlow,
                    scaleX: sx,
                    stripCount: StabilisationAnalyzer.rollingShutterStripCount
                )
            } catch {
                return nil
            }
        }

        func end() {
            guard !ended else { return }
            ended = true
            if #available(macOS 15.4, *), let proc = processor as? VTFrameProcessor {
                proc.endSession()
            }
        }

        deinit {
            end()
        }
    }
    #endif

    private static func measureRollingShutterShearVision(
        previous: CVPixelBuffer,
        current: CVPixelBuffer,
        sourceDimensions: CGSize
    ) -> Float {
        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: current)
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        let handler = VNImageRequestHandler(cvPixelBuffer: previous, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNPixelBufferObservation else {
            return 0
        }
        let flowBuffer = observation.pixelBuffer
        let flowW = Double(CVPixelBufferGetWidth(flowBuffer))
        guard flowW > 0 else { return 0 }
        let sx = Double(sourceDimensions.width) / flowW
        return fitHorizontalShearFromFlowBuffer(flowBuffer, scaleX: sx, stripCount: rollingShutterStripCount)
    }

    /// Divides a `TwoComponent32Float` optical-flow buffer into `stripCount` horizontal bands,
    /// computes MAD-filtered robust median horizontal flow per band, subtracts global median,
    /// and fits vertical shear slope via Theil-Sen median of pairwise slopes (in y-up coordinates).
    package static func fitHorizontalShearFromFlowBuffer(
        _ flowBuffer: CVPixelBuffer,
        scaleX: Double,
        stripCount: Int = rollingShutterStripCount
    ) -> Float {
        CVPixelBufferLockBaseAddress(flowBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(flowBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(flowBuffer) else { return 0 }

        let width = CVPixelBufferGetWidth(flowBuffer)
        let height = CVPixelBufferGetHeight(flowBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(flowBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(flowBuffer)
        let isHalfFloat = pixelFormat == kCVPixelFormatType_TwoComponent16Half
        let k = max(2, min(stripCount, height))
        guard width >= 4, height >= k else { return 0 }

        let xStride = max(1, width / 160)
        let yStride = max(1, height / 160)

        var stripY: [Double] = []
        var stripU: [Double] = []
        stripY.reserveCapacity(k)
        stripU.reserveCapacity(k)

        for band in 0..<k {
            let rowStart = (band * height) / k
            let rowEnd = ((band + 1) * height) / k
            guard rowEnd > rowStart else { continue }

            var samples: [Double] = []
            samples.reserveCapacity(((rowEnd - rowStart + yStride - 1) / yStride) * ((width + xStride - 1) / xStride))

            for row in stride(from: rowStart, to: rowEnd, by: yStride) {
                if isHalfFloat {
                    let rowPtr = base.advanced(by: row * bytesPerRow).assumingMemoryBound(to: Float16.self)
                    for col in stride(from: 0, to: width, by: xStride) {
                        let u = Double(rowPtr[col * 2])
                        if u.isFinite {
                            samples.append(u)
                        }
                    }
                } else {
                    let rowPtr = base.advanced(by: row * bytesPerRow).assumingMemoryBound(to: Float.self)
                    for col in stride(from: 0, to: width, by: xStride) {
                        let u = Double(rowPtr[col * 2])
                        if u.isFinite {
                            samples.append(u)
                        }
                    }
                }
            }
            guard !samples.isEmpty else { continue }

            let rawMedian = median(samples)
            let absDevs = samples.map { abs($0 - rawMedian) }
            let mad = median(absDevs)
            let threshold = max(0.5, 2.5 * mad)
            let inliers = samples.filter { abs($0 - rawMedian) <= threshold }
            let robustU = inliers.isEmpty ? rawMedian : median(inliers)

            // CVPixelBuffer row 0 is top of image (`y_norm = +0.5`); bottom row is `y_norm = -0.5`.
            let midRow = 0.5 * Double(rowStart + rowEnd)
            let yNormUp = 0.5 - midRow / Double(height)
            stripY.append(yNormUp)
            stripU.append(robustU)
        }

        guard stripU.count >= 2 else { return 0 }
        let globalU = median(stripU)
        let residuals = stripU.map { $0 - globalU }

        var pairwiseSlopes: [Double] = []
        pairwiseSlopes.reserveCapacity((stripU.count * (stripU.count - 1)) / 2)
        for i in 0..<stripU.count {
            for j in (i + 1)..<stripU.count {
                let dy = stripY[j] - stripY[i]
                guard abs(dy) > 1e-4 else { continue }
                pairwiseSlopes.append((residuals[j] - residuals[i]) / dy)
            }
        }
        guard !pairwiseSlopes.isEmpty else { return 0 }
        let slopeWork = median(pairwiseSlopes)
        let slopeFull = slopeWork * scaleX
        guard slopeFull.isFinite else { return 0 }
        return Float(slopeFull)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count & 1 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    // MARK: - Buffer & Luma Utilities

    private static func makeWorkPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &buffer
        )
        return status == kCVReturnSuccess ? buffer : nil
    }

    #if LUTTY_HAS_VT_FRAME_PROCESSOR
    private static func makeOpticalFlowBuffer(
        width: Int,
        height: Int,
        attributes: [String: Any]
    ) -> CVPixelBuffer? {
        let resolvedWidth = (attributes[kCVPixelBufferWidthKey as String] as? NSNumber)?.intValue ?? width
        let resolvedHeight = (attributes[kCVPixelBufferHeightKey as String] as? NSNumber)?.intValue ?? height
        var pixelFormat: OSType = kCVPixelFormatType_TwoComponent16Half
        if let rawFormat = attributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber {
            pixelFormat = rawFormat.uint32Value
        } else if let formats = attributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber] {
            let values = formats.map(\.uint32Value)
            if values.contains(kCVPixelFormatType_TwoComponent32Float) {
                pixelFormat = kCVPixelFormatType_TwoComponent32Float
            } else if values.contains(kCVPixelFormatType_TwoComponent16Half) {
                pixelFormat = kCVPixelFormatType_TwoComponent16Half
            } else if let first = values.first {
                pixelFormat = first
            }
        }
        var merged = attributes
        merged.removeValue(forKey: kCVPixelBufferPixelFormatTypeKey as String)
        merged.removeValue(forKey: kCVPixelBufferWidthKey as String)
        merged.removeValue(forKey: kCVPixelBufferHeightKey as String)
        if merged[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            merged[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
        }
        if merged[kCVPixelBufferMetalCompatibilityKey as String] == nil {
            merged[kCVPixelBufferMetalCompatibilityKey as String] = true
        }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            resolvedWidth,
            resolvedHeight,
            pixelFormat,
            merged as CFDictionary,
            &buffer
        )
        return status == kCVReturnSuccess ? buffer : nil
    }
    #endif

    private static func renderNormalizedWorkFrame(
        from pixelBuffer: CVPixelBuffer,
        geometry: VideoFrameGeometry,
        into target: CVPixelBuffer,
        workWidth: Int,
        workHeight: Int,
        context: CIContext
    ) {
        let raw = CIImage(cvPixelBuffer: pixelBuffer)
        let cleanRect = CVImageBufferGetCleanRect(pixelBuffer)
        let aperture = cleanRect.intersection(raw.extent)
        let oriented = (aperture.isEmpty ? raw : raw.cropped(to: aperture))
            .transformed(by: geometry.orientation)
        let extent = oriented.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let sx = CGFloat(workWidth) / extent.width
        let sy = CGFloat(workHeight) / extent.height
        let aligned = oriented.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaled = aligned.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: CGRect(x: 0, y: 0, width: workWidth, height: workHeight))
        context.render(
            scaled,
            to: target,
            bounds: CGRect(x: 0, y: 0, width: workWidth, height: workHeight),
            colorSpace: GradeEngine.rec709
        )
    }

    private static func sampleSubsampledLuma(from buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let strideStep = max(1, min(width, height) / 32)
        var luma: [UInt8] = []
        luma.reserveCapacity(((height + strideStep - 1) / strideStep) * ((width + strideStep - 1) / strideStep))
        for row in stride(from: 0, to: height, by: strideStep) {
            let ptr = base.advanced(by: row * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for col in stride(from: 0, to: width, by: strideStep) {
                let offset = col * 4
                let b = Int(ptr[offset])
                let g = Int(ptr[offset + 1])
                let r = Int(ptr[offset + 2])
                let y = (54 * r + 183 * g + 19 * b) >> 8
                luma.append(UInt8(clamping: y))
            }
        }
        return luma
    }

    /// Confirms that two frames accepted as an identity homography either match pixel-for-pixel
    /// (static locked-off camera, including uniform/dark scenes) or correlate positively at `(0, 0)`.
    private static func verifyIdentityAlignment(
        previous: CVPixelBuffer,
        current: CVPixelBuffer
    ) -> Bool {
        CVPixelBufferLockBaseAddress(previous, .readOnly)
        CVPixelBufferLockBaseAddress(current, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(current, .readOnly)
            CVPixelBufferUnlockBaseAddress(previous, .readOnly)
        }
        guard let prevBase = CVPixelBufferGetBaseAddress(previous),
              let currBase = CVPixelBufferGetBaseAddress(current) else {
            return false
        }
        let width = min(CVPixelBufferGetWidth(previous), CVPixelBufferGetWidth(current))
        let height = min(CVPixelBufferGetHeight(previous), CVPixelBufferGetHeight(current))
        guard width >= 8, height >= 8 else { return true }
        let prevBPR = CVPixelBufferGetBytesPerRow(previous)
        let currBPR = CVPixelBufferGetBytesPerRow(current)
        let xStep = max(1, width / 24)
        let yStep = max(1, height / 24)

        var n = 0.0
        var sumAbsDiff = 0.0
        var sumA = 0.0
        var sumB = 0.0
        var sumAA = 0.0
        var sumBB = 0.0
        var sumAB = 0.0

        for row in stride(from: 0, to: height, by: yStep) {
            let pPtr = prevBase.advanced(by: row * prevBPR).assumingMemoryBound(to: UInt8.self)
            let cPtr = currBase.advanced(by: row * currBPR).assumingMemoryBound(to: UInt8.self)
            for col in stride(from: 0, to: width, by: xStep) {
                let o = col * 4
                let a = Double(54 * Int(pPtr[o + 2]) + 183 * Int(pPtr[o + 1]) + 19 * Int(pPtr[o])) / 256.0
                let b = Double(54 * Int(cPtr[o + 2]) + 183 * Int(cPtr[o + 1]) + 19 * Int(cPtr[o])) / 256.0
                n += 1
                sumAbsDiff += abs(a - b)
                sumA += a
                sumB += b
                sumAA += a * a
                sumBB += b * b
                sumAB += a * b
            }
        }
        guard n >= 16 else { return true }
        let mad = sumAbsDiff / (n * 255.0)
        if mad < 0.02 { return true }
        let varA = sumAA - (sumA * sumA) / n
        let varB = sumBB - (sumB * sumB) / n
        guard varA > 1e-3 && varB > 1e-3 else { return false }
        let ncc = (sumAB - (sumA * sumB) / n) / sqrt(varA * varB)
        return ncc.isFinite && ncc >= 0.25
    }

    /// Rejects spurious phase-correlation peaks from `VNTranslationalImageRegistrationRequest`
    /// on unalignable frames (e.g., uncorrelated noise or chaotic motion) via subsampled NCC.
    private static func verifyTranslationalAlignment(
        previous: CVPixelBuffer,
        current: CVPixelBuffer,
        dx: Double,
        dy: Double
    ) -> Bool {
        CVPixelBufferLockBaseAddress(previous, .readOnly)
        CVPixelBufferLockBaseAddress(current, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(current, .readOnly)
            CVPixelBufferUnlockBaseAddress(previous, .readOnly)
        }
        guard let prevBase = CVPixelBufferGetBaseAddress(previous),
              let currBase = CVPixelBufferGetBaseAddress(current) else {
            return false
        }
        let width = min(CVPixelBufferGetWidth(previous), CVPixelBufferGetWidth(current))
        let height = min(CVPixelBufferGetHeight(previous), CVPixelBufferGetHeight(current))
        guard width >= 8, height >= 8 else { return false }
        let prevBPR = CVPixelBufferGetBytesPerRow(previous)
        let currBPR = CVPixelBufferGetBytesPerRow(current)

        // Vision alignmentTransform is in lower-left y-up pixels; buffer row 0 is top (y-down).
        let shiftCol = Int(dx.rounded())
        let shiftRow = Int((-dy).rounded())

        let xStep = max(1, width / 24)
        let yStep = max(1, height / 24)

        var n = 0.0
        var sumA = 0.0
        var sumB = 0.0
        var sumAA = 0.0
        var sumBB = 0.0
        var sumAB = 0.0

        for prevRow in stride(from: 0, to: height, by: yStep) {
            let currRow = prevRow + shiftRow
            guard currRow >= 0 && currRow < height else { continue }
            let pPtr = prevBase.advanced(by: prevRow * prevBPR).assumingMemoryBound(to: UInt8.self)
            let cPtr = currBase.advanced(by: currRow * currBPR).assumingMemoryBound(to: UInt8.self)
            for prevCol in stride(from: 0, to: width, by: xStep) {
                let currCol = prevCol + shiftCol
                guard currCol >= 0 && currCol < width else { continue }
                let po = prevCol * 4
                let co = currCol * 4
                let a = Double(54 * Int(pPtr[po + 2]) + 183 * Int(pPtr[po + 1]) + 19 * Int(pPtr[po])) / 256.0
                let b = Double(54 * Int(cPtr[co + 2]) + 183 * Int(cPtr[co + 1]) + 19 * Int(cPtr[co])) / 256.0
                n += 1
                sumA += a
                sumB += b
                sumAA += a * a
                sumBB += b * b
                sumAB += a * b
            }
        }
        guard n >= 16 else { return false }
        let varA = sumAA - (sumA * sumA) / n
        let varB = sumBB - (sumB * sumB) / n
        guard varA > 1e-3 && varB > 1e-3 else { return false }
        let cov = sumAB - (sumA * sumB) / n
        let ncc = cov / sqrt(varA * varB)
        return ncc.isFinite && ncc >= 0.25
    }

    private static func computeLumaMAD(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var sum = 0
        for i in 0..<count {
            sum += abs(Int(a[i]) - Int(b[i]))
        }
        return Double(sum) / (Double(count) * 255.0)
    }
}
