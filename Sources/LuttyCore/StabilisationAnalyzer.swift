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
    public static let analyzerVersion = 3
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
        /// Left out for picture analysis, so tracks saved before other sources existed are still found.
        let motionSource: String?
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

    private struct AnalysisHubs: Sendable {
        let progress: ProgressHub
        let checkpoint: CheckpointHub
    }

    private let cache: AnalysisCache?
    private var memoryCache: [String: StabilisationMotionTrack] = [:]
    private var memoryOrder: [String] = []
    private let inFlight = SingleFlightGroup<String, StabilisationMotionTrack>()
    private var digestGeneration: [String: UInt64] = [:]
    private var motionSources: [SourceFingerprint: StabilisationCameraMotion.Source] = [:]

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

    /// Whether the clip carries its camera's motion data. Reads a few kilobytes the first time.
    private func motionSource(for fingerprint: SourceFingerprint, _ source: URL) async -> StabilisationCameraMotion.Source {
        if let known = motionSources[fingerprint] { return known }
        let found = await StabilisationCameraMotion.source(of: source)
        if motionSources.count >= 256 { motionSources.removeAll() }
        motionSources[fingerprint] = found
        return found
    }

    /// Read-only lookup: returns a cached motion track from memory or `AnalysisCache` without running Vision.
    /// Runs `AnalysisCache` disk I/O off the actor in `Task.detached`.
    public func cachedTrack(for source: URL, includeRollingShutter: Bool = false) async -> StabilisationMotionTrack? {
        guard let fingerprint = SourceFingerprint(source) else { return nil }
        let motion = await motionSource(for: fingerprint, source)
        let track = await storedTrack(for: fingerprint, includeRollingShutter: includeRollingShutter, motion: motion)
        if case .unavailable(let reason) = motion { return track?.noting(reason) }
        return track
    }

    private func storedTrack(for fingerprint: SourceFingerprint, includeRollingShutter: Bool,
                             motion: StabilisationCameraMotion.Source) async -> StabilisationMotionTrack? {
        let variants = includeRollingShutter ? [true] : [false, true]
        let keysToCheck = variants.compactMap { try? Self.cacheKey(for: fingerprint, includeRollingShutter: $0, motion: motion) }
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
        let motion = await motionSource(for: fingerprint, source)
        try Task.checkCancellation()
        let key = try Self.cacheKey(for: fingerprint, includeRollingShutter: includeRollingShutter, motion: motion)
        let digest = key.digest
        func result(_ track: StabilisationMotionTrack, cached: Bool) -> AnalysisResult {
            var track = track
            if case .unavailable(let reason) = motion { track = track.noting(reason) }
            return AnalysisResult(track: track, cached: cached, elapsedMilliseconds: Self.milliseconds(since: started))
        }

        if !force {
            if let cached = await storedTrack(for: fingerprint, includeRollingShutter: includeRollingShutter, motion: motion) {
                await progress?(1.0)
                return result(cached, cached: true)
            }
        } else {
            memoryCache.removeValue(forKey: digest)
            memoryOrder.removeAll { $0 == digest }
            digestGeneration[digest, default: 0] &+= 1
            inFlight.cancel(for: digest)
        }

        let generation = digestGeneration[digest, default: 0]
        let cacheToUse = self.cache

        // Register the flight synchronously while still isolated on this actor so overlapping
        // `force: true` calls cannot race across an `await` boundary and overwrite `activeByKey`.
        let registered = try inFlight.startOrJoin(
            key: digest,
            coalesce: !force,
            priority: .userInitiated,
            makeContext: {
                AnalysisHubs(progress: ProgressHub(), checkpoint: CheckpointHub())
            },
            onJoin: { waiterID, hubs in
                hubs.progress.add(id: waiterID, handler: progress)
                hubs.checkpoint.add(id: waiterID, handler: checkpoint)
            },
            onLeave: { waiterID, hubs in
                hubs.progress.remove(id: waiterID)
                hubs.checkpoint.remove(id: waiterID)
            },
            operation: { [weak self] hubs in
                let track = try await Self.analyzeMotion(
                    source: source,
                    includeRollingShutter: includeRollingShutter,
                    motion: motion,
                    progress: { fraction in
                        await hubs.progress.broadcast(fraction)
                    },
                    checkpoint: {
                        try await hubs.checkpoint.checkpoint()
                    }
                )
                // Persist inside the shared completion path before returning to ANY waiter so
                // cancelling Caller 1 never drops memory/disk cache persistence for Caller 2.
                let stillCurrent = await self?.isCurrentGeneration(generation, for: digest) ?? true
                if stillCurrent, SourceFingerprint(source) == fingerprint {
                    if let cacheToUse {
                        Self.writeTrackToDiskCache(track, for: key, cache: cacheToUse)
                    }
                    await self?.storeInMemoryIfCurrent(
                        track: track,
                        digest: digest,
                        generation: generation
                    )
                }
                return track
            }
        )
        return result(try await inFlight.awaitFlight(registered), cached: false)
    }

    /// Takes the camera's own motion data when the clip has it and it fits the picture, and analyses the picture
    /// otherwise.
    static func analyzeMotion(
        source: URL,
        includeRollingShutter: Bool,
        motion: StabilisationCameraMotion.Source,
        progress: @escaping @Sendable (Double) async -> Void,
        checkpoint: @escaping @Sendable () async throws -> Void
    ) async throws -> StabilisationMotionTrack {
        var note: String?
        if motion == .available {
            do {
                return try await StabilisationCameraMotion.track(for: source, progress: progress, checkpoint: checkpoint)
            } catch is StabilisationCameraMotion.Mismatch {
                note = StabilisationCameraMotion.mismatch
            } catch let failure as SonyCameraMotion.Failure {
                note = failure.reason
            }
        }
        let track = try await analyzeUncached(source: source, includeRollingShutter: includeRollingShutter,
                                              progress: progress, checkpoint: checkpoint)
        return note.map(track.noting) ?? track
    }

    private func isCurrentGeneration(_ generation: UInt64, for digest: String) -> Bool {
        digestGeneration[digest, default: 0] == generation
    }

    private func storeInMemoryIfCurrent(
        track: StabilisationMotionTrack,
        digest: String,
        generation: UInt64
    ) {
        if digestGeneration[digest, default: 0] == generation {
            storeInMemory(track, digest: digest)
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

    static func cacheKey(
        for fingerprint: SourceFingerprint,
        includeRollingShutter: Bool,
        motion: StabilisationCameraMotion.Source = .none
    ) throws -> AnalysisCacheKey {
        let params = CacheParameters(
            analyzerVersion: analyzerVersion,
            workingLongEdge: workingLongEdge,
            includeRollingShutter: includeRollingShutter,
            stripCount: rollingShutterStripCount,
            motionSource: motion == .available ? StabilisationCameraMotion.sonySource : nil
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

        guard let workBuffers = makeWorkPixelBufferPool(width: workWidth, height: workHeight) else {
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

        var lastReportedProgress = -1.0

        #if LUTTY_HAS_VT_FRAME_PROCESSOR
        let vtSession = includeRollingShutter ? VTOpticalFlowSession(width: workWidth, height: workHeight) : nil
        defer { vtSession?.end() }
        let measuresShearPerPair = includeRollingShutter && vtSession == nil
        #else
        let measuresShearPerPair = includeRollingShutter
        #endif

        await progress?(0.0)

        let workFrames = WorkFrameSource(
            reader: reader, output: trackOutput, buffers: workBuffers, geometry: geometry,
            width: workWidth, height: workHeight, context: context
        )
        let readerQueue = MediaReaderQueue("stabilisation")
        // Each frame pair registers on its own, so pairs overlap. The VideoToolbox session is sequential, so its
        // shear is measured where the results are consumed, in order.
        try await withOrderedAnalysis(limit: 4) { () -> WorkFramePair? in
            while true {
                try Task.checkCancellation()
                if let checkpoint {
                    try await checkpoint()
                }
                switch try await workFrames.next(on: readerQueue) {
                case .frame(let pair): return pair
                case .skipped: continue
                case .finished: return nil
                }
            }
        } analyse: { (pair: WorkFramePair) -> MeasuredPair in
            guard let previous = pair.previous else {
                return MeasuredPair(pair: pair, delta: .identity, shear: 0)
            }
            return autoreleasepool {
                let delta = registerPair(
                    previous: previous.buffer,
                    current: pair.current.buffer,
                    sourceDimensions: sourceDimensions
                )
                let shear: Float
                if measuresShearPerPair {
                    #if LUTTY_HAS_VT_FRAME_PROCESSOR
                    shear = measureRollingShutterShearVision(
                        previous: previous.buffer,
                        current: pair.current.buffer,
                        sourceDimensions: sourceDimensions
                    )
                    #else
                    shear = measureRollingShutterShear(
                        previous: previous.buffer,
                        current: pair.current.buffer,
                        sourceDimensions: sourceDimensions
                    )
                    #endif
                } else {
                    shear = 0
                }
                return MeasuredPair(pair: pair, delta: delta, shear: shear)
            }
        } consume: { measured in
            try Task.checkCancellation()
            let current = measured.pair.current
            let pts = current.time
            let frameIndex = frameTimestamps.count
            frameTimestamps.append(.init(pts))

            if let prev = measured.pair.previous {
                let lumaMAD = computeLumaMAD(prev.luma, current.luma)
                let delta = measured.delta
                #if LUTTY_HAS_VT_FRAME_PROCESSOR
                var shear = measured.shear
                if let vtSession {
                    autoreleasepool {
                        shear = vtSession.measureShear(
                            previous: prev.buffer,
                            previousPTS: prev.time,
                            current: current.buffer,
                            currentPTS: pts,
                            sourceDimensions: sourceDimensions
                        ) ?? measureRollingShutterShearVision(
                            previous: prev.buffer,
                            current: current.buffer,
                            sourceDimensions: sourceDimensions
                        )
                    }
                }
                #else
                let shear = measured.shear
                #endif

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

            if let progress {
                let fraction = min(0.99, max(0.0, pts.seconds / totalSeconds))
                if fraction - lastReportedProgress >= 0.02 {
                    lastReportedProgress = fraction
                    await progress(fraction)
                }
            }
            return true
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

    /// A rendered work frame. Nothing writes to the buffer again until every reference to it is gone.
    private struct WorkFrame: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let time: CMTime
        let luma: [UInt8]
    }

    private struct WorkFramePair: Sendable {
        let previous: WorkFrame?
        let current: WorkFrame
    }

    private struct MeasuredPair: Sendable {
        let pair: WorkFramePair
        let delta: StabilisationMotionTrack.FrameMotionDelta
        let shear: Float
    }

    /// Decodes frames in order and renders them at the working size. `next` runs only on the reader queue,
    /// one call at a time.
    private final class WorkFrameSource: @unchecked Sendable {
        enum Step {
            case frame(WorkFramePair)
            case skipped
            case finished
        }

        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let buffers: CVPixelBufferPool
        private let geometry: VideoFrameGeometry
        private let width: Int
        private let height: Int
        private let context: CIContext
        private var previous: WorkFrame?

        init(
            reader: AVAssetReader, output: AVAssetReaderTrackOutput, buffers: CVPixelBufferPool,
            geometry: VideoFrameGeometry, width: Int, height: Int, context: CIContext
        ) {
            self.reader = reader
            self.output = output
            self.buffers = buffers
            self.geometry = geometry
            self.width = width
            self.height = height
            self.context = context
        }

        func next(on queue: isolated MediaReaderQueue) throws -> Step {
            try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return .finished }
                let pts = sample.presentationTimeStamp
                guard pts.isNumeric, let pixelBuffer = sample.imageBuffer else { return .skipped }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, buffers, &buffer)
                guard let target = buffer else {
                    throw LuttyError.message("Could not allocate working buffers for motion analysis.")
                }
                StabilisationAnalyzer.renderNormalizedWorkFrame(
                    from: pixelBuffer,
                    geometry: geometry,
                    into: target,
                    workWidth: width,
                    workHeight: height,
                    context: context
                )
                let current = WorkFrame(
                    buffer: target, time: pts, luma: StabilisationAnalyzer.sampleSubsampledLuma(from: target)
                )
                defer { previous = current }
                return .frame(WorkFramePair(previous: previous, current: current))
            }
        }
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

        // Vision's homography reaches only about 12 pixels. A larger move gets a wrong answer at full confidence, so
        // one that fits the pixels poorly competes with the plain shift, which Vision finds at any distance, and with
        // a homography of what the two frames share after that shift.
        var best: Registration?
        if let found = homography(from: previous, to: current),
           isUsable(found.matrix, in: workExtent),
           let match = matchPixels(previous, current, through: found.matrix), match.isPlausible {
            best = Registration(matrix: found.matrix, confidence: max(0.1, found.confidence), match: match)
        }
        if (best?.match.correlation ?? 0) < 0.98,
           let shift = translation(from: previous, to: current),
           hypot(shift.dx, shift.dy) <= 0.35 * hypot(workW, workH) {
            if hypot(shift.dx, shift.dy) > 8,
               let found = homography(from: previous, to: current, shiftedBy: shift),
               isUsable(found.matrix, in: workExtent),
               let match = matchPixels(previous, current, through: found.matrix), match.isPlausible,
               match.isClearlyBetter(than: best?.match) {
                best = Registration(matrix: found.matrix, confidence: max(0.1, found.confidence), match: match)
            }
            let matrix = StabilisationMath.translation(shift.dx, shift.dy)
            // Noise and chaotic motion give a shift too, but it correlates with nothing.
            if let match = matchPixels(previous, current, through: matrix), match.correlation >= 0.25,
               match.isClearlyBetter(than: best?.match) {
                best = Registration(matrix: matrix, confidence: max(0.1, shift.confidence * 0.7), match: match,
                                    isTranslation: true)
            }
        }
        guard let best else {
            return .init(matrix: matrix_identity_double3x3, dx: 0, dy: 0, dAngle: 0, dLogScale: 0, confidence: 0)
        }
        if best.isTranslation {
            let dx = best.matrix.columns.2.x * sx, dy = best.matrix.columns.2.y * sy
            return .init(
                matrix: StabilisationMath.translation(dx, dy),
                dx: dx,
                dy: dy,
                dAngle: 0,
                dLogScale: 0,
                confidence: best.confidence,
                isTranslationalFallback: true,
                isSceneCut: false
            )
        }
        return .fromHomography(
            StabilisationMath.normalizedHomography(scaleUp * best.matrix * scaleDown),
            sourceDimensions: sourceDimensions,
            confidence: best.confidence,
            isTranslationalFallback: false,
            isSceneCut: false
        )
    }

    /// One reading of the movement between two frames, in working pixels.
    private struct Registration {
        let matrix: simd_double3x3
        let confidence: Float
        let match: PixelMatch
        var isTranslation = false
    }

    private static func isUsable(_ homography: simd_double3x3, in extent: CGRect) -> Bool {
        StabilisationMath.isWellConditioned(
            homography,
            in: extent,
            detRange: 0.6...1.6,
            minW: 0.2,
            maxCornerShiftFraction: 0.35
        )
    }

    /// Vision's homography from `previous` to `current`.
    private static func homography(
        from previous: CVPixelBuffer, to current: CVPixelBuffer
    ) -> (matrix: simd_double3x3, confidence: Float)? {
        // Vision's warpTransform aligns targetedCVPixelBuffer (floating) -> handler (reference).
        // Passing `previous` as floating and `current` as reference yields `previous -> current` directly.
        let request = VNHomographicImageRegistrationRequest(targetedCVPixelBuffer: previous)
        let handler = VNImageRequestHandler(cvPixelBuffer: current, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNImageHomographicAlignmentObservation else { return nil }
        let f = observation.warpTransform
        return (simd_double3x3(
            SIMD3(Double(f.columns.0.x), Double(f.columns.0.y), Double(f.columns.0.z)),
            SIMD3(Double(f.columns.1.x), Double(f.columns.1.y), Double(f.columns.1.z)),
            SIMD3(Double(f.columns.2.x), Double(f.columns.2.y), Double(f.columns.2.z))
        ), observation.confidence)
    }

    /// The homography between the parts of the two frames that show the same thing once `previous` has moved by
    /// `shift`, given for the whole frames.
    private static func homography(
        from previous: CVPixelBuffer, to current: CVPixelBuffer, shiftedBy shift: (dx: Double, dy: Double, confidence: Float)
    ) -> (matrix: simd_double3x3, confidence: Float)? {
        let dx = Int(shift.dx.rounded()), dy = Int(shift.dy.rounded())
        let height = CVPixelBufferGetHeight(current)
        let shared = CGSize(width: CVPixelBufferGetWidth(current) - abs(dx), height: height - abs(dy))
        guard shared.width >= 32, shared.height >= 32 else { return nil }
        CVPixelBufferLockBaseAddress(previous, .readOnly)
        CVPixelBufferLockBaseAddress(current, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(current, .readOnly)
            CVPixelBufferUnlockBaseAddress(previous, .readOnly)
        }
        // Shifts are y-up, and buffer row 0 is the top.
        let before = (column: max(0, -dx), row: max(0, dy)), after = (column: max(0, dx), row: max(0, -dy))
        guard let previousPart = window(of: previous, column: before.column, row: before.row, size: shared),
              let currentPart = window(of: current, column: after.column, row: after.row, size: shared),
              let found = homography(from: previousPart, to: currentPart) else { return nil }
        func origin(_ corner: (column: Int, row: Int)) -> (x: Double, y: Double) {
            (Double(corner.column), Double(height - corner.row) - shared.height)
        }
        let from = origin(before), to = origin(after)
        return (StabilisationMath.translation(to.x, to.y) * found.matrix * StabilisationMath.translation(-from.x, -from.y),
                found.confidence)
    }

    /// Part of a locked BGRA buffer, sharing its memory.
    private static func window(of buffer: CVPixelBuffer, column: Int, row: Int, size: CGSize) -> CVPixelBuffer? {
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var part: CVPixelBuffer?
        CVPixelBufferCreateWithBytes(
            nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
            base.advanced(by: row * bytesPerRow + column * 4), bytesPerRow, nil, nil, nil, &part
        )
        return part
    }

    /// Vision's plain shift from `previous` to `current`, in working pixels, y up.
    private static func translation(
        from previous: CVPixelBuffer, to current: CVPixelBuffer
    ) -> (dx: Double, dy: Double, confidence: Float)? {
        let request = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: previous)
        let handler = VNImageRequestHandler(cvPixelBuffer: current, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNImageTranslationAlignmentObservation else { return nil }
        let t = observation.alignmentTransform
        guard t.tx.isFinite, t.ty.isFinite else { return nil }
        return (Double(t.tx), Double(t.ty), observation.confidence)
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

    private static func makeWorkPixelBufferPool(width: Int, height: Int) -> CVPixelBufferPool? {
        let attrs: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        return pool
    }

    /// One work frame, for `StabilisationCameraMotion`, which needs only two at a time.
    static func makeWorkPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        guard let pool = makeWorkPixelBufferPool(width: width, height: height) else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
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

    static func renderNormalizedWorkFrame(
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

    /// How well one frame fits another after a movement.
    private struct PixelMatch {
        /// From -1 to 1. Zero when either frame is flat where they overlap.
        let correlation: Double
        /// From 0 to 1.
        let meanDifference: Double

        /// Flat and dark scenes have nothing to correlate, but hardly differ.
        var isPlausible: Bool { meanDifference < 0.02 || correlation >= 0.25 }

        /// Explains at least half of what `other` leaves unexplained.
        func isClearlyBetter(than other: PixelMatch?) -> Bool {
            guard let other else { return true }
            return 1 - correlation < 0.5 * (1 - other.correlation)
        }
    }

    /// Compares a grid of points in `previous` with where `movement` puts them in `current`. `movement` is in pixels, y up.
    private static func matchPixels(
        _ previous: CVPixelBuffer, _ current: CVPixelBuffer, through movement: simd_double3x3
    ) -> PixelMatch? {
        CVPixelBufferLockBaseAddress(previous, .readOnly)
        CVPixelBufferLockBaseAddress(current, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(current, .readOnly)
            CVPixelBufferUnlockBaseAddress(previous, .readOnly)
        }
        guard let prevBase = CVPixelBufferGetBaseAddress(previous)?.assumingMemoryBound(to: UInt8.self),
              let currBase = CVPixelBufferGetBaseAddress(current)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = min(CVPixelBufferGetWidth(previous), CVPixelBufferGetWidth(current))
        let height = min(CVPixelBufferGetHeight(previous), CVPixelBufferGetHeight(current))
        let prevBPR = CVPixelBufferGetBytesPerRow(previous)
        let currBPR = CVPixelBufferGetBytesPerRow(current)
        func luma(_ base: UnsafeMutablePointer<UInt8>, _ bytesPerRow: Int, _ column: Int, _ row: Int) -> Double {
            let o = row * bytesPerRow + column * 4
            return Double(54 * Int(base[o + 2]) + 183 * Int(base[o + 1]) + 19 * Int(base[o])) / 256.0
        }

        let grid = 48
        var n = 0.0
        var sumAbsDiff = 0.0
        var sumA = 0.0
        var sumB = 0.0
        var sumAA = 0.0
        var sumBB = 0.0
        var sumAB = 0.0
        for j in 0..<grid {
            let prevRow = (2 * j + 1) * height / (2 * grid)
            for i in 0..<grid {
                let prevCol = (2 * i + 1) * width / (2 * grid)
                let moved = movement * SIMD3(Double(prevCol) + 0.5, Double(height - prevRow) - 0.5, 1)
                let column = moved.x / moved.z - 0.5
                let row = Double(height) - moved.y / moved.z - 0.5
                guard column >= 0, row >= 0, column < Double(width - 1), row < Double(height - 1) else { continue }
                let x = Int(column), y = Int(row)
                let fx = column - Double(x), fy = row - Double(y)
                let a = luma(prevBase, prevBPR, prevCol, prevRow)
                let b = (luma(currBase, currBPR, x, y) * (1 - fx) + luma(currBase, currBPR, x + 1, y) * fx) * (1 - fy)
                    + (luma(currBase, currBPR, x, y + 1) * (1 - fx) + luma(currBase, currBPR, x + 1, y + 1) * fx) * fy
                n += 1
                sumAbsDiff += abs(a - b)
                sumA += a
                sumB += b
                sumAA += a * a
                sumBB += b * b
                sumAB += a * b
            }
        }
        guard n >= 16 else { return nil }
        let varA = sumAA - (sumA * sumA) / n
        let varB = sumBB - (sumB * sumB) / n
        let correlation = varA > 1e-3 && varB > 1e-3 ? (sumAB - (sumA * sumB) / n) / sqrt(varA * varB) : 0
        return PixelMatch(correlation: correlation, meanDifference: sumAbsDiff / (n * 255.0))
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
