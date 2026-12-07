import CoreGraphics
import CoreMedia
import Foundation
import Vision

// MARK: - Confidence Sidecar Types

/// Per-frame tracking state persisted in `ObjectTrackSidecar` alongside the `.lmask` pack.
public enum ObjectTrackFrameState: String, Codable, Hashable, Sendable {
    case tracked
    case occluded
    case lost
    case cut
}

/// Measured per-frame tracking confidence record for one source timestamp.
public struct ObjectTrackFrameConfidence: Codable, Hashable, Sendable {
    public let time: Double
    public let state: ObjectTrackFrameState
    public let matteIoU: Double?
    public let boxConfidence: Double?
    public let flowValidFraction: Double?

    public init(
        time: Double,
        state: ObjectTrackFrameState,
        matteIoU: Double? = nil,
        boxConfidence: Double? = nil,
        flowValidFraction: Double? = nil
    ) {
        self.time = time
        self.state = state
        self.matteIoU = matteIoU
        self.boxConfidence = boxConfidence
        self.flowValidFraction = flowValidFraction
    }
}

/// Per-frame confidence sidecar persisted in `AnalysisCache` under `featureID = "objects.track"`,
/// keyed identically to the corresponding `.lmask` pack (same `SourceFingerprint`, model ID/version,
/// schema version, and `TrackCacheParameters` including the `obj:v1:...` fragment).
public struct ObjectTrackSidecar: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public static let featureID = "objects.track"

    public let version: Int
    public let frames: [ObjectTrackFrameConfidence]

    public init(version: Int = Self.currentVersion, frames: [ObjectTrackFrameConfidence]) {
        self.version = version
        self.frames = frames
    }

    /// Contiguous source-time intervals marked `.lost`.
    public var lostRanges: [MaskTrackRange] {
        Self.contiguousRanges(in: frames) { $0.state == .lost }
    }

    /// Contiguous source-time intervals with written mattes (`.tracked` or `.occluded`).
    public var coverageRanges: [MaskTrackRange] {
        Self.contiguousRanges(in: frames) { $0.state == .tracked || $0.state == .occluded }
    }

    /// Deduplicated cut timestamps recorded in this sidecar.
    public var cutTimes: [Double] {
        SmartMaskTracker.deduplicateCuts(
            frames.compactMap { ($0.state == .cut && $0.time.isFinite) ? $0.time : nil }
        )
    }

    private static func contiguousRanges(
        in frames: [ObjectTrackFrameConfidence],
        matching predicate: (ObjectTrackFrameConfidence) -> Bool
    ) -> [MaskTrackRange] {
        let sorted = frames
            .filter { $0.time.isFinite }
            .sorted { $0.time < $1.time }
        guard !sorted.isEmpty else { return [] }

        let nominalDT = estimatedFrameDuration(in: sorted)
        let maxContinuationGap = max(0.5, 4.0 * nominalDT)

        var ranges: [MaskTrackRange] = []
        var currentStart: Double?
        var currentEnd: Double?

        for frame in sorted {
            if predicate(frame) {
                if let prevEnd = currentEnd,
                   frame.time - prevEnd <= maxContinuationGap {
                    currentEnd = frame.time
                } else {
                    if let start = currentStart, let end = currentEnd {
                        ranges.append(MaskTrackRange(start: start, end: end))
                    }
                    currentStart = frame.time
                    currentEnd = frame.time
                }
            } else {
                if let start = currentStart, let end = currentEnd {
                    ranges.append(MaskTrackRange(start: start, end: end))
                }
                currentStart = nil
                currentEnd = nil
            }
        }
        if let start = currentStart, let end = currentEnd {
            ranges.append(MaskTrackRange(start: start, end: end))
        }
        return ranges
    }

    private static func estimatedFrameDuration(in sorted: [ObjectTrackFrameConfidence]) -> Double {
        guard sorted.count >= 2 else { return 1.0 / 30.0 }
        var diffs: [Double] = []
        diffs.reserveCapacity(min(sorted.count - 1, 32))
        for i in 1..<min(sorted.count, 33) {
            let dt = sorted[i].time - sorted[i - 1].time
            if dt > 1e-5 && dt < 2.0 {
                diffs.append(dt)
            }
        }
        guard !diffs.isEmpty else { return 1.0 / 30.0 }
        diffs.sort()
        return diffs[diffs.count / 2]
    }
}

/// Summary returned when `ObjectTracker` finishes tracking a video object mask.
public struct ObjectTrackResult: Sendable {
    public let handle: MaskTrackHandle
    public let sidecar: ObjectTrackSidecar
    public let modelID: String
    public let framesTracked: Int
    public let cutsDetected: [Double]
    public let coverage: [MaskTrackRange]
    public let lostRanges: [MaskTrackRange]
    public let cacheBytes: Int64
    public let elapsedMilliseconds: Int
    public let trackedSegmentIDs: [UUID]

    public init(
        handle: MaskTrackHandle,
        sidecar: ObjectTrackSidecar,
        modelID: String,
        framesTracked: Int,
        cutsDetected: [Double],
        coverage: [MaskTrackRange],
        lostRanges: [MaskTrackRange],
        cacheBytes: Int64,
        elapsedMilliseconds: Int,
        trackedSegmentIDs: [UUID]
    ) {
        self.handle = handle
        self.sidecar = sidecar
        self.modelID = modelID
        self.framesTracked = framesTracked
        self.cutsDetected = cutsDetected
        self.coverage = coverage
        self.lostRanges = lostRanges
        self.cacheBytes = cacheBytes
        self.elapsedMilliseconds = elapsedMilliseconds
        self.trackedSegmentIDs = trackedSegmentIDs
    }

    /// View compatible with `SmartMaskTracker`'s `MaskTrackResult` for shared resolver/CLI paths.
    public var maskTrackResult: MaskTrackResult {
        MaskTrackResult(
            handle: handle,
            modelID: modelID,
            framesTracked: framesTracked,
            cutsDetected: cutsDetected,
            coverage: coverage,
            cacheBytes: cacheBytes,
            elapsedMilliseconds: elapsedMilliseconds,
            trackedSegmentIDs: trackedSegmentIDs
        )
    }
}

// MARK: - Pure State Machine

/// Pure, deterministic state machine governing Plan 15 object-track confidence transitions:
/// - Tracks consecutive low-confidence frames (`boxConfidence < 0.3` OR `flowValidFraction < 0.20`).
/// - Buffers `< 5` consecutive bad frames and flushes them as `.occluded` if the track recovers.
/// - On the 5th consecutive bad frame, transitions to `.lost` starting at the *first* bad frame,
///   discarding buffered bad mattes so nothing is written to `.lmask` during occlusion/Lost.
/// - Every `redetectInterval` (default `15`) Lost frames, requests re-detection and validates
///   both box IoU (`>= 0.3` vs predicted box) and matte continuity IoU (`>= 0.3` vs last good
///   matte shifted by box center delta) before resuming.
/// - Cuts flush any `< 5` pending frames, emit `.cut`, and halt the span immediately.
package struct ObjectTrackStateMachine: Sendable {
    package struct Config: Hashable, Sendable {
        package var boxConfidenceThreshold: Double
        package var flowValidThreshold: Double
        package var lostConsecutiveThreshold: Int
        package var redetectInterval: Int
        package var resumeBoxIoUThreshold: Double
        package var resumeMatteIoUThreshold: Double
        package var samKeyframeInterval: Int
        package var samIoURepromptThreshold: Double

        package init(
            boxConfidenceThreshold: Double = 0.3,
            flowValidThreshold: Double = 0.20,
            lostConsecutiveThreshold: Int = 5,
            redetectInterval: Int = 15,
            resumeBoxIoUThreshold: Double = 0.3,
            resumeMatteIoUThreshold: Double = 0.3,
            samKeyframeInterval: Int = 3,
            samIoURepromptThreshold: Double = 0.88
        ) {
            self.boxConfidenceThreshold = boxConfidenceThreshold
            self.flowValidThreshold = flowValidThreshold
            self.lostConsecutiveThreshold = max(1, lostConsecutiveThreshold)
            self.redetectInterval = max(1, redetectInterval)
            self.resumeBoxIoUThreshold = resumeBoxIoUThreshold
            self.resumeMatteIoUThreshold = resumeMatteIoUThreshold
            self.samKeyframeInterval = max(1, samKeyframeInterval)
            self.samIoURepromptThreshold = samIoURepromptThreshold
        }
    }

    package struct CommittedFrame: Sendable {
        package let pts: CMTime
        package let pixels: [UInt8]
    }

    package struct RedetectCandidate: Sendable {
        package let box: ObjectBox
        package let confidence: Double
        package let pixels: [UInt8]

        package init(box: ObjectBox, confidence: Double, pixels: [UInt8]) {
            self.box = box
            self.confidence = confidence
            self.pixels = pixels
        }
    }

    package struct StepResult: Sendable {
        package let committedFrames: [CommittedFrame]
        package let sidecarRecords: [ObjectTrackFrameConfidence]
        package let shouldStop: Bool
        package let shouldAttemptRedetect: Bool
        package let predictedBox: ObjectBox
    }

    private struct PendingBadFrame: Sendable {
        let time: Double
        let pts: CMTime
        let matteIoU: Double?
        let boxConfidence: Double
        let flowValidFraction: Double?
        let pixels: [UInt8]
    }

    package let config: Config
    package let width: Int
    package let height: Int
    package private(set) var isLost: Bool = false
    package private(set) var consecutiveBadCount: Int = 0
    package private(set) var lostFrameCount: Int = 0
    package private(set) var stepsSinceKeyframe: Int = 0
    package private(set) var lastGoodBox: ObjectBox
    package private(set) var lastGoodMatte: [UInt8]
    package private(set) var velocityX: Double = 0
    package private(set) var velocityY: Double = 0
    private var pendingBad: [PendingBadFrame] = []

    package init(
        seedBox: ObjectBox,
        seedMatte: [UInt8],
        width: Int,
        height: Int,
        config: Config = Config()
    ) {
        self.config = config
        self.width = width
        self.height = height
        self.lastGoodBox = seedBox
        self.lastGoodMatte = seedMatte
    }

    /// True when the measured frame signals violate the box confidence or optical-flow validity floor.
    package static func isBadSignal(
        boxConfidence: Double,
        flowValidFraction: Double?,
        config: Config
    ) -> Bool {
        let lowBox = !boxConfidence.isFinite || boxConfidence < config.boxConfidenceThreshold
        let lowFlow: Bool
        if let flow = flowValidFraction {
            lowFlow = !flow.isFinite || flow < config.flowValidThreshold
        } else {
            lowFlow = false
        }
        return lowBox || lowFlow
    }

    /// True when SAM re-prompting should run on the next tracked frame per Plan 10's keyframe rule.
    package func needsSAMKeyframe(warpedVsPrevIoU: Double) -> Bool {
        (stepsSinceKeyframe + 1 >= config.samKeyframeInterval) ||
            (!warpedVsPrevIoU.isFinite || warpedVsPrevIoU < config.samIoURepromptThreshold)
    }

    /// Predicts the expected object box `stepsAhead` frames after `lastGoodBox`, clamping velocity drift.
    package func predictedBox(stepsAhead: Int = 1) -> ObjectBox {
        guard stepsAhead > 0, lastGoodBox.isValid else { return lastGoodBox }
        let rawDX = velocityX * Double(stepsAhead)
        let rawDY = velocityY * Double(stepsAhead)
        let clampedDX = max(-0.35, min(0.35, rawDX.isFinite ? rawDX : 0))
        let clampedDY = max(-0.35, min(0.35, rawDY.isFinite ? rawDY : 0))
        let maxOriginX = max(0.0, 1.0 - lastGoodBox.width)
        let maxOriginY = max(0.0, 1.0 - lastGoodBox.height)
        let nx = min(maxOriginX, max(0.0, lastGoodBox.x + clampedDX))
        let ny = min(maxOriginY, max(0.0, lastGoodBox.y + clampedDY))
        let candidate = ObjectBox(x: nx, y: ny, width: lastGoodBox.width, height: lastGoodBox.height)
        return candidate.isValid ? candidate : lastGoodBox
    }

    /// Records a cut boundary: flushes any `< lostConsecutiveThreshold` pending occluded frames,
    /// emits a `.cut` sidecar record, and signals propagation to stop.
    package mutating func recordCut(at time: Double) -> StepResult {
        let flushed = flushPendingAsOccluded()
        let cutRecord = ObjectTrackFrameConfidence(
            time: time,
            state: .cut,
            matteIoU: nil,
            boxConfidence: nil,
            flowValidFraction: nil
        )
        return StepResult(
            committedFrames: flushed.frames,
            sidecarRecords: flushed.records + [cutRecord],
            shouldStop: true,
            shouldAttemptRedetect: false,
            predictedBox: lastGoodBox
        )
    }

    /// Advances the state machine by one frame when `!isLost`.
    package mutating func stepActive(
        time: Double,
        pts: CMTime,
        boxConfidence: Double,
        flowValidFraction: Double?,
        matteIoU: Double,
        box: ObjectBox,
        pixels: [UInt8],
        usedSAMKeyframe: Bool
    ) -> StepResult {
        let safeConf = boxConfidence.isFinite ? min(1.0, max(0.0, boxConfidence)) : 0.0
        let safeFlow = flowValidFraction.map { $0.isFinite ? min(1.0, max(0.0, $0)) : 0.0 }
        let safeIoU = matteIoU.isFinite ? min(1.0, max(0.0, matteIoU)) : 0.0

        if Self.isBadSignal(boxConfidence: safeConf, flowValidFraction: safeFlow, config: config) {
            consecutiveBadCount += 1
            pendingBad.append(PendingBadFrame(
                time: time,
                pts: pts,
                matteIoU: safeIoU,
                boxConfidence: safeConf,
                flowValidFraction: safeFlow,
                pixels: pixels
            ))
            if consecutiveBadCount >= config.lostConsecutiveThreshold {
                isLost = true
                lostFrameCount = pendingBad.count
                let lostRecords = pendingBad.map { bad in
                    ObjectTrackFrameConfidence(
                        time: bad.time,
                        state: .lost,
                        matteIoU: nil,
                        boxConfidence: bad.boxConfidence,
                        flowValidFraction: bad.flowValidFraction
                    )
                }
                pendingBad.removeAll()
                return StepResult(
                    committedFrames: [],
                    sidecarRecords: lostRecords,
                    shouldStop: false,
                    shouldAttemptRedetect: false,
                    predictedBox: predictedBox(stepsAhead: lostFrameCount)
                )
            }
            return StepResult(
                committedFrames: [],
                sidecarRecords: [],
                shouldStop: false,
                shouldAttemptRedetect: false,
                predictedBox: predictedBox(stepsAhead: consecutiveBadCount)
            )
        }

        // Good frame: flush any brief (< 5 frame) occlusion buffer as `.occluded`, then commit this frame.
        let hadBriefOcclusion = !pendingBad.isEmpty
        let flushed = flushPendingAsOccluded()
        consecutiveBadCount = 0

        if box.isValid {
            if !hadBriefOcclusion, lastGoodBox.isValid {
                let prevCX = lastGoodBox.x + lastGoodBox.width * 0.5
                let prevCY = lastGoodBox.y + lastGoodBox.height * 0.5
                let nextCX = box.x + box.width * 0.5
                let nextCY = box.y + box.height * 0.5
                let stepDX = nextCX - prevCX
                let stepDY = nextCY - prevCY
                velocityX = 0.5 * velocityX + 0.5 * stepDX
                velocityY = 0.5 * velocityY + 0.5 * stepDY
            } else {
                velocityX = 0
                velocityY = 0
            }
            lastGoodBox = box
        }
        lastGoodMatte = pixels
        stepsSinceKeyframe = usedSAMKeyframe ? 0 : (stepsSinceKeyframe + 1)

        let record = ObjectTrackFrameConfidence(
            time: time,
            state: .tracked,
            matteIoU: safeIoU,
            boxConfidence: safeConf,
            flowValidFraction: safeFlow
        )
        return StepResult(
            committedFrames: flushed.frames + [CommittedFrame(pts: pts, pixels: pixels)],
            sidecarRecords: flushed.records + [record],
            shouldStop: false,
            shouldAttemptRedetect: false,
            predictedBox: lastGoodBox
        )
    }

    /// Advances the state machine by one frame while `isLost == true`.
    /// When `shouldAttemptRedetect` is `true`, the caller MUST follow up with `resolveRedetect(...)`
    /// to produce the frame's committed output and sidecar record.
    package mutating func stepWhileLost(
        time: Double,
        boxConfidence: Double? = nil,
        flowValidFraction: Double? = nil
    ) -> StepResult {
        lostFrameCount += 1
        let predicted = predictedBox(stepsAhead: lostFrameCount)
        if lostFrameCount % config.redetectInterval == 0 {
            return StepResult(
                committedFrames: [],
                sidecarRecords: [],
                shouldStop: false,
                shouldAttemptRedetect: true,
                predictedBox: predicted
            )
        }
        let record = ObjectTrackFrameConfidence(
            time: time,
            state: .lost,
            matteIoU: nil,
            boxConfidence: boxConfidence,
            flowValidFraction: flowValidFraction
        )
        return StepResult(
            committedFrames: [],
            sidecarRecords: [record],
            shouldStop: false,
            shouldAttemptRedetect: false,
            predictedBox: predicted
        )
    }

    /// Evaluates re-detection candidates on a Lost checkpoint frame.
    /// A candidate resumes the track ONLY if:
    /// 1. `ObjectDetectionMerge.iou(candidate.box, predictedBox) >= resumeBoxIoUThreshold` (`0.3`), AND
    /// 2. `MaskOpticalFlow.maskIoU(shiftedLastGoodMatte, candidate.pixels) >= resumeMatteIoUThreshold` (`0.3`), AND
    /// 3. `candidate.pixels` is non-empty.
    /// Otherwise the track stays `.lost` and writes no matte frame.
    package mutating func resolveRedetect(
        time: Double,
        pts: CMTime,
        candidates: [RedetectCandidate],
        flowValidFraction: Double? = nil
    ) -> StepResult {
        let predicted = predictedBox(stepsAhead: lostFrameCount)
        let boxMatched: [(candidate: RedetectCandidate, boxIoU: Double)] = candidates
            .compactMap { candidate in
                guard candidate.box.isValid, candidate.pixels.count == width * height else { return nil }
                let iou = ObjectDetectionMerge.iou(candidate.box, predicted)
                guard iou >= config.resumeBoxIoUThreshold else { return nil }
                return (candidate, iou)
            }
            .sorted { lhs, rhs in
                if lhs.boxIoU != rhs.boxIoU { return lhs.boxIoU > rhs.boxIoU }
                return lhs.candidate.confidence > rhs.candidate.confidence
            }

        var bestFailedContinuity: (iou: Double, confidence: Double)?
        for entry in boxMatched {
            let candidate = entry.candidate
            guard !SmartMatteResult.measure(gray8: candidate.pixels).isEmpty else { continue }
            let shifted = ObjectTracker.shiftGray8(
                lastGoodMatte,
                width: width,
                height: height,
                fromBox: lastGoodBox,
                toBox: candidate.box
            )
            let continuityIoU = MaskOpticalFlow.maskIoU(shifted, candidate.pixels)
            if continuityIoU >= config.resumeMatteIoUThreshold {
                isLost = false
                consecutiveBadCount = 0
                lostFrameCount = 0
                stepsSinceKeyframe = 0
                lastGoodBox = candidate.box
                lastGoodMatte = candidate.pixels
                velocityX = 0
                velocityY = 0
                let safeConf = candidate.confidence.isFinite ? min(1.0, max(0.0, candidate.confidence)) : 0.0
                let record = ObjectTrackFrameConfidence(
                    time: time,
                    state: .tracked,
                    matteIoU: continuityIoU,
                    boxConfidence: safeConf,
                    flowValidFraction: flowValidFraction
                )
                return StepResult(
                    committedFrames: [CommittedFrame(pts: pts, pixels: candidate.pixels)],
                    sidecarRecords: [record],
                    shouldStop: false,
                    shouldAttemptRedetect: false,
                    predictedBox: candidate.box
                )
            }
            if bestFailedContinuity == nil || continuityIoU > bestFailedContinuity!.iou {
                bestFailedContinuity = (continuityIoU, candidate.confidence)
            }
        }

        let record = ObjectTrackFrameConfidence(
            time: time,
            state: .lost,
            matteIoU: bestFailedContinuity?.iou,
            boxConfidence: bestFailedContinuity?.confidence,
            flowValidFraction: flowValidFraction
        )
        return StepResult(
            committedFrames: [],
            sidecarRecords: [record],
            shouldStop: false,
            shouldAttemptRedetect: false,
            predictedBox: predicted
        )
    }

    /// Flushes any remaining `< lostConsecutiveThreshold` pending frames at the end of a span.
    package mutating func finish() -> StepResult {
        let flushed = flushPendingAsOccluded()
        consecutiveBadCount = 0
        return StepResult(
            committedFrames: flushed.frames,
            sidecarRecords: flushed.records,
            shouldStop: false,
            shouldAttemptRedetect: false,
            predictedBox: lastGoodBox
        )
    }

    private mutating func flushPendingAsOccluded() -> (frames: [CommittedFrame], records: [ObjectTrackFrameConfidence]) {
        guard !pendingBad.isEmpty else { return ([], []) }
        let frames = pendingBad.map { CommittedFrame(pts: $0.pts, pixels: $0.pixels) }
        let records = pendingBad.map { bad in
            ObjectTrackFrameConfidence(
                time: bad.time,
                state: .occluded,
                matteIoU: bad.matteIoU,
                boxConfidence: bad.boxConfidence,
                flowValidFraction: bad.flowValidFraction
            )
        }
        pendingBad.removeAll()
        return (frames, records)
    }
}

// MARK: - Injectable Test Seam

/// Optional internal/test hooks allowing deterministic verification of Lost/resume transitions
/// and bounded correction frame counts without depending on Vision box-tracker heuristics.
package struct ObjectTrackHooks: Sendable {
    package typealias FrameProcessedCallback = @Sendable (Double) -> Void
    package typealias TrackBoxOverride = @Sendable (
        _ time: Double,
        _ image: CGImage,
        _ previousBox: ObjectBox
    ) -> (box: ObjectBox, confidence: Double)
    package typealias FlowOverride = @Sendable (
        _ time: Double,
        _ prevImage: CGImage,
        _ currImage: CGImage
    ) -> (forward: MaskOpticalFlow.FlowField?, backward: MaskOpticalFlow.FlowField?, validFractionOverride: Double?)?
    package typealias RedetectOverride = @Sendable (
        _ time: Double,
        _ image: CGImage,
        _ predictedBox: ObjectBox
    ) async throws -> [ObjectTrackStateMachine.RedetectCandidate]

    package var stateMachineConfig: ObjectTrackStateMachine.Config
    package var onFrameProcessed: FrameProcessedCallback?
    package var trackBox: TrackBoxOverride?
    package var computeFlow: FlowOverride?
    package var redetect: RedetectOverride?

    package static let live = ObjectTrackHooks()

    package init(
        stateMachineConfig: ObjectTrackStateMachine.Config = ObjectTrackStateMachine.Config(),
        onFrameProcessed: FrameProcessedCallback? = nil,
        trackBox: TrackBoxOverride? = nil,
        computeFlow: FlowOverride? = nil,
        redetect: RedetectOverride? = nil
    ) {
        self.stateMachineConfig = stateMachineConfig
        self.onFrameProcessed = onFrameProcessed
        self.trackBox = trackBox
        self.computeFlow = computeFlow
        self.redetect = redetect
    }
}

// MARK: - Object Tracker

/// Plan 15 Stage 3 video object tracker built over `SmartMaskTracker`'s video streaming,
/// cut detection, optical-flow warping, and `.lmask` v1 storage.
package enum ObjectTracker {
    /// Looks up a cached `.lmask` object track handle from `AnalysisArtifactStore` via `MaskTrackStore`.
    package static func cachedTrack(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        cache: AnalysisCache? = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live
    ) async -> MaskTrackHandle? {
        guard config.kind == .object,
              GradeEngine.isVideo(source),
              let objectTrack = config.objectTrack,
              !objectTrack.keyframes.isEmpty else {
            return nil
        }
        return await SmartMaskTracker.anyCachedTrack(
            config: config,
            source: source,
            grade: grade,
            cache: cache,
            visionProvider: visionProvider,
            samProvider: samProvider
        )
    }

    /// Builds the `AnalysisCacheKey` for `ObjectTrackSidecar` (`featureID = "objects.track"`)
    /// sharing identical source, model, schema, and parameter identity with the `.lmask` pack.
    package static func sidecarCacheKey(
        from prepared: SmartMaskTracker.PreparedTrackKey
    ) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: prepared.fingerprint,
            featureID: ObjectTrackSidecar.featureID,
            modelID: prepared.modelID,
            modelVersion: prepared.modelVersion,
            parameters: prepared.parameters,
            schemaVersion: SmartMaskTracker.trackSchemaVersion
        )
    }

    /// Saves `sidecar` as canonical JSON into `AnalysisCache` under `key`.
    package static func saveSidecar(
        _ sidecar: ObjectTrackSidecar,
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        generation: String? = nil
    ) throws {
        guard let cache else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(sidecar)
        try cache.put(data, for: key, generation: generation)
    }

    /// Loads `ObjectTrackSidecar` for `key` from `AnalysisCache`, returning `nil` on miss or version mismatch.
    package static func loadSidecar(
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared
    ) -> ObjectTrackSidecar? {
        guard let cache,
              let snapshot = try? cache.get([key]),
              let data = snapshot.hits[key],
              let decoded = try? JSONDecoder().decode(ObjectTrackSidecar.self, from: data),
              decoded.version == ObjectTrackSidecar.currentVersion else {
            return nil
        }
        return decoded
    }

    /// Looks up the persisted `ObjectTrackSidecar` for `config` on `source` without running inference.
    package static func sidecar(
        for config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        cache: AnalysisCache? = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live
    ) async -> ObjectTrackSidecar? {
        guard config.kind == .object,
              GradeEngine.isVideo(source),
              let objectTrack = config.objectTrack,
              !objectTrack.keyframes.isEmpty,
              let prepared = try? await SmartMaskTracker.buildTrackCacheKey(
                  config: config,
                  source: source,
                  grade: grade,
                  scope: .clip,
                  anchorSourceTime: config.sourceTime,
                  visionProvider: visionProvider,
                  samProvider: samProvider
              ),
              let key = try? sidecarCacheKey(from: prepared) else {
            return nil
        }
        return loadSidecar(for: key, cache: cache)
    }

    /// Computes the correction re-propagation interval for the keyframe nearest `correctionSourceTime`.
    /// - Re-propagates forward from `k_i` to `k_{i+1}` (exclusive) or `rangeEnd` (inclusive).
    /// - If `k_i` is the earliest keyframe and `rangeStart < k_i.sourceTime`, starts at `rangeStart`
    ///   so the backward prefix is included while leaving `[k_{i+1}, rangeEnd]` untouched.
    package static func correctionInterval(
        forKeyframeAt correctionSourceTime: Double,
        in keyframes: [ObjectKeyframe],
        rangeStart: Double,
        rangeEnd: Double
    ) -> (interval: MaskTrackRange, exclusiveEnd: Bool, keyframeIndex: Int)? {
        guard !keyframes.isEmpty, correctionSourceTime.isFinite, rangeStart.isFinite, rangeEnd.isFinite else {
            return nil
        }
        var bestIndex = 0
        var bestDist = Double.infinity
        for (idx, kf) in keyframes.enumerated() {
            let d = abs(kf.sourceTime - correctionSourceTime)
            if d < bestDist {
                bestDist = d
                bestIndex = idx
            }
        }
        let kf = keyframes[bestIndex]
        let clampedKFTime = min(rangeEnd, max(rangeStart, kf.sourceTime))
        let start = (bestIndex == 0 && rangeStart < clampedKFTime) ? rangeStart : clampedKFTime
        let hasNext = (bestIndex + 1) < keyframes.count
        let end: Double
        if hasNext {
            end = min(rangeEnd, max(start, keyframes[bestIndex + 1].sourceTime))
        } else {
            end = max(start, rangeEnd)
        }
        return (MaskTrackRange(start: start, end: end), hasNext, bestIndex)
    }

    /// Tracks a video object smart mask (`config.kind == .object`) across `scope` (`.segment` or `.clip`),
    /// seeded from all keyframes in `config.objectTrack.keyframes`, persisting both the `.lmask` pack
    /// and the `ObjectTrackSidecar` confidence record.
    package static func track(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        scope: MaskTrackScope = .segment,
        anchorSourceTime: Double? = nil,
        priority: AnalysisPriority = .interactive,
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live,
        objectDetectionEngine: ObjectDetectionEngine = .live,
        forceRetrack: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil,
        hooks: ObjectTrackHooks = .live
    ) async throws -> ObjectTrackResult {
        try Task.checkCancellation()
        let objectTrack = try validateObjectTrackRequest(config: config, source: source)

        let startClock = ContinuousClock.now
        let prepared = try await SmartMaskTracker.buildTrackCacheKey(
            config: config,
            source: source,
            grade: grade,
            scope: scope,
            anchorSourceTime: anchorSourceTime,
            visionProvider: visionProvider,
            samProvider: samProvider
        )
        let sidecarKey = try sidecarCacheKey(from: prepared)
        let existingTrack = try? MaskTrackStore.open(for: prepared.cacheKey, cache: cache)
        let existingSidecar = loadSidecar(for: sidecarKey, cache: cache)

        if !forceRetrack,
           let existingTrack,
           let existingSidecar,
           (existingTrack.covers(rangeStart: prepared.rangeStart, rangeEnd: prepared.rangeEnd) ||
            sidecarCovers(existingSidecar, rangeStart: prepared.rangeStart, rangeEnd: prepared.rangeEnd)) {
            let coveredIDs = SmartMaskTracker.coveredSegmentIDs(in: prepared.clipSegments, track: existingTrack)
            return ObjectTrackResult(
                handle: existingTrack,
                sidecar: existingSidecar,
                modelID: prepared.modelID,
                framesTracked: existingTrack.frameCount,
                cutsDetected: existingTrack.cutsDetected,
                coverage: existingTrack.coverageRanges,
                lostRanges: existingSidecar.lostRanges,
                cacheBytes: existingTrack.byteSize,
                elapsedMilliseconds: SmartMaskTracker.elapsedMilliseconds(since: startClock),
                trackedSegmentIDs: coveredIDs
            )
        }

        return try await executeTrack(
            objectTrack: objectTrack,
            prepared: prepared,
            sidecarKey: sidecarKey,
            windowStart: prepared.rangeStart,
            windowEnd: prepared.rangeEnd,
            exclusiveEnd: false,
            source: source,
            priority: priority,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            objectDetectionEngine: objectDetectionEngine,
            existingTrack: forceRetrack ? nil : existingTrack,
            existingSidecar: forceRetrack ? nil : existingSidecar,
            startClock: startClock,
            onProgress: onProgress,
            hooks: hooks
        )
    }

    /// Re-tracks ONLY `interval` (clamped to the resolved `scope` span), preserving untouched frames
    /// and sidecar records from `existingTrack` / `existingSidecar` outside `interval`.
    package static func trackInterval(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        interval: MaskTrackRange,
        exclusiveEnd: Bool = false,
        scope: MaskTrackScope = .clip,
        anchorSourceTime: Double? = nil,
        priority: AnalysisPriority = .interactive,
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live,
        objectDetectionEngine: ObjectDetectionEngine = .live,
        existingTrack: MaskTrackHandle? = nil,
        existingSidecar: ObjectTrackSidecar? = nil,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil,
        hooks: ObjectTrackHooks = .live
    ) async throws -> ObjectTrackResult {
        try Task.checkCancellation()
        let objectTrack = try validateObjectTrackRequest(config: config, source: source)

        let startClock = ContinuousClock.now
        let prepared = try await SmartMaskTracker.buildTrackCacheKey(
            config: config,
            source: source,
            grade: grade,
            scope: scope,
            anchorSourceTime: anchorSourceTime ?? interval.start,
            visionProvider: visionProvider,
            samProvider: samProvider
        )
        let sidecarKey = try sidecarCacheKey(from: prepared)
        let baseTrack = existingTrack ?? (try? MaskTrackStore.open(for: prepared.cacheKey, cache: cache))
        let baseSidecar = existingSidecar ?? loadSidecar(for: sidecarKey, cache: cache)

        let windowStart = min(prepared.rangeEnd, max(prepared.rangeStart, interval.start))
        let windowEnd = min(prepared.rangeEnd, max(windowStart, interval.end))

        return try await executeTrack(
            objectTrack: objectTrack,
            prepared: prepared,
            sidecarKey: sidecarKey,
            windowStart: windowStart,
            windowEnd: windowEnd,
            exclusiveEnd: exclusiveEnd,
            source: source,
            priority: priority,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            objectDetectionEngine: objectDetectionEngine,
            existingTrack: baseTrack,
            existingSidecar: baseSidecar,
            startClock: startClock,
            onProgress: onProgress,
            hooks: hooks
        )
    }

    /// Re-propagates ONLY the neighbour interval governed by the correction keyframe at
    /// `correctionSourceTime`, splicing the new frames and sidecar entries into `existingTrack` /
    /// `existingSidecar` without re-decoding untouched spans.
    package static func trackCorrection(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        correctionSourceTime: Double,
        scope: MaskTrackScope = .clip,
        priority: AnalysisPriority = .interactive,
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live,
        objectDetectionEngine: ObjectDetectionEngine = .live,
        existingTrack: MaskTrackHandle? = nil,
        existingSidecar: ObjectTrackSidecar? = nil,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil,
        hooks: ObjectTrackHooks = .live
    ) async throws -> ObjectTrackResult {
        try Task.checkCancellation()
        let objectTrack = try validateObjectTrackRequest(config: config, source: source)

        let startClock = ContinuousClock.now
        let prepared = try await SmartMaskTracker.buildTrackCacheKey(
            config: config,
            source: source,
            grade: grade,
            scope: scope,
            anchorSourceTime: correctionSourceTime,
            visionProvider: visionProvider,
            samProvider: samProvider
        )
        guard let bounds = correctionInterval(
            forKeyframeAt: correctionSourceTime,
            in: objectTrack.keyframes,
            rangeStart: prepared.rangeStart,
            rangeEnd: prepared.rangeEnd
        ) else {
            throw LuttyError.message("Object track has no keyframe for correction re-propagation.")
        }
        let sidecarKey = try sidecarCacheKey(from: prepared)
        let baseTrack = existingTrack ?? (try? MaskTrackStore.open(for: prepared.cacheKey, cache: cache))
        let baseSidecar = existingSidecar ?? loadSidecar(for: sidecarKey, cache: cache)

        return try await executeTrack(
            objectTrack: objectTrack,
            prepared: prepared,
            sidecarKey: sidecarKey,
            windowStart: bounds.interval.start,
            windowEnd: bounds.interval.end,
            exclusiveEnd: bounds.exclusiveEnd,
            source: source,
            priority: priority,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            objectDetectionEngine: objectDetectionEngine,
            existingTrack: baseTrack,
            existingSidecar: baseSidecar,
            startClock: startClock,
            onProgress: onProgress,
            hooks: hooks
        )
    }

    // MARK: - Pure Geometry & Pixel Helpers

    /// Converts a top-left normalized `ObjectBox` to Vision's bottom-left normalized `CGRect`.
    package static func visionBoundingBox(from box: ObjectBox) -> CGRect {
        let minX = min(1.0, max(0.0, box.x))
        let maxX = min(1.0, max(minX, box.x + box.width))
        let minYTop = min(1.0, max(0.0, box.y))
        let maxYTop = min(1.0, max(minYTop, box.y + box.height))
        return CGRect(
            x: minX,
            y: max(0.0, 1.0 - maxYTop),
            width: max(1e-4, maxX - minX),
            height: max(1e-4, maxYTop - minYTop)
        )
    }

    /// Integer-pixel translation of an L8 grayscale matte (zero-filling out-of-bounds pixels).
    /// Used both as the optical-flow-unavailable warp fallback and for Lost re-detection matte continuity.
    package static func shiftGray8(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        dx: Int,
        dy: Int
    ) -> [UInt8] {
        guard width > 0, height > 0, pixels.count >= width * height else { return pixels }
        let count = width * height
        if dx == 0 && dy == 0 {
            return pixels.count == count ? pixels : Array(pixels.prefix(count))
        }
        var out = [UInt8](repeating: 0, count: count)
        for y in 0..<height {
            let srcY = y - dy
            guard srcY >= 0, srcY < height else { continue }
            let dstRow = y * width
            let srcRow = srcY * width
            for x in 0..<width {
                let srcX = x - dx
                guard srcX >= 0, srcX < width else { continue }
                out[dstRow + x] = pixels[srcRow + srcX]
            }
        }
        return out
    }

    /// Integer-pixel translation of an L8 grayscale matte by the normalized box-center delta `toBox - fromBox`.
    package static func shiftGray8(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        fromBox: ObjectBox,
        toBox: ObjectBox
    ) -> [UInt8] {
        let fromCX = fromBox.x + fromBox.width * 0.5
        let fromCY = fromBox.y + fromBox.height * 0.5
        let toCX = toBox.x + toBox.width * 0.5
        let toCY = toBox.y + toBox.height * 0.5
        let dx = Int(((toCX - fromCX) * Double(width)).rounded())
        let dy = Int(((toCY - fromCY) * Double(height)).rounded())
        return shiftGray8(pixels, width: width, height: height, dx: dx, dy: dy)
    }

    /// Measures the fraction of sampled foreground pixels (`>= 128`) whose forward optical flow lands
    /// in-bounds and passes forward-backward consistency against `backwardFlow`.
    package static func measureFlowValidFraction(
        foregroundPixels: [UInt8],
        width: Int,
        height: Int,
        forwardFlow: MaskOpticalFlow.FlowField,
        backwardFlow: MaskOpticalFlow.FlowField?
    ) -> Double {
        guard width > 0, height > 0, foregroundPixels.count >= width * height else { return 0 }
        let step = max(1, min(width, height) / 32)
        let consistencyLimit = max(3.0, 0.02 * Float(min(width, height)))
        var total = 0
        var valid = 0
        for y in stride(from: 0, to: height, by: step) {
            let row = y * width
            for x in stride(from: 0, to: width, by: step) {
                guard foregroundPixels[row + x] >= 128 else { continue }
                total += 1
                let px = Float(x)
                let py = Float(y)
                let (fdx, fdy) = forwardFlow.sampleDisplacement(
                    atPixelX: px, y: py, imageWidth: width, imageHeight: height
                )
                let nx = px + fdx
                let ny = py + fdy
                guard nx >= 0, ny >= 0, nx <= Float(width - 1), ny <= Float(height - 1) else {
                    continue
                }
                if let backwardFlow {
                    let (bdx, bdy) = backwardFlow.sampleDisplacement(
                        atPixelX: nx, y: ny, imageWidth: width, imageHeight: height
                    )
                    if hypot(fdx + bdx, fdy + bdy) > consistencyLimit {
                        continue
                    }
                }
                valid += 1
            }
        }
        guard total > 0 else { return 0 }
        return Double(valid) / Double(total)
    }

    // MARK: - Core Execution Pipeline

    private struct IntervalTrackOutput: Sendable {
        let width: Int
        let height: Int
        let frames: [MaskTrackCompressedFrame]
        let sidecarFrames: [ObjectTrackFrameConfidence]
        let cuts: [Double]
    }

    private struct ScheduledOutput: Sendable {
        let handle: MaskTrackHandle
        let sidecar: ObjectTrackSidecar
    }

    private static func validateObjectTrackRequest(
        config: SmartMaskConfig,
        source: URL
    ) throws -> ObjectTrackRef {
        guard GradeEngine.isVideo(source) else {
            throw LuttyError.message("Object tracking requires a video clip.")
        }
        guard config.kind == .object else {
            throw LuttyError.message("ObjectTracker requires a SmartMaskConfig with kind == .object.")
        }
        guard let objectTrack = config.objectTrack, !objectTrack.keyframes.isEmpty else {
            throw LuttyError.message("Object tracking requires an objectTrack with at least one keyframe.")
        }
        try objectTrack.validate()
        return objectTrack
    }

    private static func executeTrack(
        objectTrack: ObjectTrackRef,
        prepared: SmartMaskTracker.PreparedTrackKey,
        sidecarKey: AnalysisCacheKey,
        windowStart: Double,
        windowEnd: Double,
        exclusiveEnd: Bool,
        source: URL,
        priority: AnalysisPriority,
        cache: AnalysisCache?,
        scheduler: AnalysisScheduler,
        samProvider: SAM2MatteProvider,
        objectDetectionEngine: ObjectDetectionEngine,
        existingTrack: MaskTrackHandle?,
        existingSidecar: ObjectTrackSidecar?,
        startClock: ContinuousClock.Instant,
        onProgress: (@Sendable (AnalysisProgress) -> Void)?,
        hooks: ObjectTrackHooks
    ) async throws -> ObjectTrackResult {
        let request = AnalysisJobRequest(
            cacheKey: prepared.cacheKey,
            title: "Track \(objectTrack.name)",
            featureID: ObjectTrackSidecar.featureID,
            sourceURL: source,
            modelID: CoreMLSAM2Backend.manifestModelID,
            weightClass: .heavy,
            priority: priority
        )

        let scheduled: ScheduledOutput = try await scheduler.submit(request) { context in
            let report: @Sendable (AnalysisProgress) -> Void = { progress in
                context.reportProgress(progress)
                onProgress?(progress)
            }
            try await context.checkpoint()
            report(AnalysisProgress(fraction: 0.0, stage: "Preparing video stream", detail: source.lastPathComponent))

            let streamSource = try await SmartMaskTracker.VideoStreamSource.open(source: source, input: prepared.input)
            let tracked = try await trackKeyframesWindow(
                stream: streamSource,
                objectTrack: objectTrack,
                windowStart: windowStart,
                windowEnd: windowEnd,
                exclusiveEnd: exclusiveEnd,
                anchorSeconds: prepared.anchorSeconds,
                explicitCuts: prepared.explicitCutTimes,
                samProvider: samProvider,
                objectDetectionEngine: objectDetectionEngine,
                sourceKeyPrefix: prepared.cacheKey.digest,
                context: context,
                report: report,
                hooks: hooks
            )

            guard tracked.width > 0, tracked.height > 0,
                  (!tracked.frames.isEmpty || !tracked.sidecarFrames.isEmpty) else {
                throw LuttyError.message("No video frames found in the requested object tracking range.")
            }

            let merged = mergeOutput(
                newOutput: tracked,
                existingTrack: existingTrack,
                existingSidecar: existingSidecar,
                replaceStart: windowStart,
                replaceEnd: windowEnd,
                exclusiveEnd: exclusiveEnd,
                nominalFrameDuration: streamSource.nominalFrameDuration
            )

            try await context.checkpoint()
            report(AnalysisProgress(fraction: 0.96, stage: "Saving object track pack"))
            let saved = try MaskTrackStore.saveCompressed(
                width: tracked.width,
                height: tracked.height,
                frames: merged.frames,
                cuts: merged.cuts,
                coverage: merged.ranges,
                for: prepared.cacheKey,
                cache: cache
            )
            let sidecar = ObjectTrackSidecar(
                version: ObjectTrackSidecar.currentVersion,
                frames: merged.sidecarFrames
            )
            try saveSidecar(sidecar, for: sidecarKey, cache: cache)
            report(AnalysisProgress(fraction: 1.0, stage: "Tracked \(saved.frameCount) frames"))
            return ScheduledOutput(handle: saved, sidecar: sidecar)
        }

        let coveredIDs = SmartMaskTracker.coveredSegmentIDs(in: prepared.clipSegments, track: scheduled.handle)
        return ObjectTrackResult(
            handle: scheduled.handle,
            sidecar: scheduled.sidecar,
            modelID: prepared.modelID,
            framesTracked: scheduled.handle.frameCount,
            cutsDetected: scheduled.handle.cutsDetected,
            coverage: scheduled.handle.coverageRanges,
            lostRanges: scheduled.sidecar.lostRanges,
            cacheBytes: scheduled.handle.byteSize,
            elapsedMilliseconds: SmartMaskTracker.elapsedMilliseconds(since: startClock),
            trackedSegmentIDs: coveredIDs
        )
    }

    // MARK: - Keyframe-Interval Propagation

    private static func trackKeyframesWindow(
        stream: SmartMaskTracker.VideoStreamSource,
        objectTrack: ObjectTrackRef,
        windowStart: Double,
        windowEnd: Double,
        exclusiveEnd: Bool,
        anchorSeconds: Double,
        explicitCuts: [Double],
        samProvider: SAM2MatteProvider,
        objectDetectionEngine: ObjectDetectionEngine,
        sourceKeyPrefix: String,
        context: AnalysisJobContext,
        report: @Sendable (AnalysisProgress) -> Void,
        hooks: ObjectTrackHooks
    ) async throws -> IntervalTrackOutput {
        let eps = max(1e-4, 0.25 * stream.nominalFrameDuration)
        let activeKeyframes: [(keyframe: ObjectKeyframe, anchorTime: Double)] = {
            let inWindow = objectTrack.keyframes.filter { kf in
                let afterStart = kf.sourceTime >= windowStart - eps
                let beforeEnd = exclusiveEnd
                    ? (kf.sourceTime < windowEnd - eps)
                    : (kf.sourceTime <= windowEnd + eps)
                return afterStart && beforeEnd
            }
            if !inWindow.isEmpty {
                return inWindow.map { ($0, min(windowEnd, max(windowStart, $0.sourceTime))) }
            }
            let clampedAnchor = min(windowEnd, max(windowStart, anchorSeconds))
            if let nearest = SmartMaskResolver.selectKeyframe(
                from: objectTrack,
                forSourceTime: clampedAnchor,
                isVideo: true
            ) {
                return [(nearest, clampedAnchor)]
            }
            return []
        }()

        guard !activeKeyframes.isEmpty else {
            throw LuttyError.message("Object track has no keyframe available for tracking.")
        }

        let totalSpan = max(stream.nominalFrameDuration, windowEnd - windowStart)
        var width = 0
        var height = 0
        var allCompressed: [MaskTrackCompressedFrame] = []
        var allSidecar: [ObjectTrackFrameConfidence] = []
        var allCuts: [Double] = []

        for (idx, entry) in activeKeyframes.enumerated() {
            try await context.checkpoint()
            let keyframe = entry.keyframe
            let seedTargetTime = entry.anchorTime
            let nextKFTime: Double? = (idx + 1 < activeKeyframes.count)
                ? activeKeyframes[idx + 1].anchorTime
                : nil
            let forwardEnd = nextKFTime ?? windowEnd
            let forwardExclusive = (nextKFTime != nil) || exclusiveEnd

            guard let seedFrame = try await stream.frameNearest(
                to: seedTargetTime,
                in: windowStart,
                end: windowEnd,
                context: context
            ) else {
                continue
            }
            if width == 0 {
                width = seedFrame.image.width
                height = seedFrame.image.height
            }
            hooks.onFrameProcessed?(seedFrame.pts.seconds)

            let seedPixels = try await segmentSeedKeyframe(
                keyframe: keyframe,
                trackLabel: objectTrack.label,
                frame: seedFrame,
                samProvider: samProvider,
                objectDetectionEngine: objectDetectionEngine,
                sourceKeyPrefix: sourceKeyPrefix
            )
            let seedBox = ObjectDetectionEngine.boundingBox(
                ofGray8: seedPixels,
                width: width,
                height: height,
                threshold: 128
            ) ?? keyframe.bounds
            let seedSig = MaskCutDetector.signature(for: seedFrame.image)
            let stickySeedInfo = stickySeedPrompts(for: keyframe)

            allCompressed.append(MaskTrackStore.compressFrame(
                pts: seedFrame.pts,
                shotIndex: 0,
                pixels: seedPixels
            ))
            allSidecar.append(ObjectTrackFrameConfidence(
                time: seedFrame.pts.seconds,
                state: .tracked,
                matteIoU: 1.0,
                boxConfidence: 1.0,
                flowValidFraction: nil
            ))

            // 1. Bounded-chunk backward pass from the earliest keyframe to windowStart.
            if idx == 0, seedFrame.pts.seconds > windowStart + eps {
                var backMachine = ObjectTrackStateMachine(
                    seedBox: seedBox,
                    seedMatte: seedPixels,
                    width: width,
                    height: height,
                    config: hooks.stateMachineConfig
                )
                let backBoxTracker = VisionBoxTracker()
                if hooks.trackBox == nil {
                    backBoxTracker.prime(on: seedFrame.image, box: seedBox)
                }

                var prevImage = seedFrame.image
                var prevPixels = seedPixels
                var prevBox = seedBox
                var prevSig = seedSig
                var lastProcessedTime = seedFrame.pts.seconds
                let chunkSpan = max(0.5, Double(SmartMaskTracker.backwardChunkFrames) * stream.nominalFrameDuration)
                var chunkEnd = lastProcessedTime
                var hitCut = false

                while chunkEnd > windowStart + eps && !hitCut {
                    try await context.checkpoint()
                    let chunkStart = max(windowStart, chunkEnd - chunkSpan)
                    let chunk = try await stream.decodeChunk(
                        from: chunkStart,
                        to: chunkEnd,
                        maxFrames: SmartMaskTracker.backwardChunkFrames + 16,
                        context: context
                    )
                    let earlier = chunk.filter {
                        $0.pts.seconds < lastProcessedTime - eps &&
                        $0.pts.seconds >= windowStart - eps
                    }
                    if earlier.isEmpty {
                        if chunkStart <= windowStart + eps { break }
                        chunkEnd = chunkStart
                        continue
                    }

                    for currFrame in earlier.reversed() {
                        try await context.checkpoint()
                        let currTime = currFrame.pts.seconds
                        hooks.onFrameProcessed?(currTime)
                        let currSig = MaskCutDetector.signature(for: currFrame.image)
                        let isVisualCut = (currSig != nil && prevSig != nil && MaskCutDetector.isCut(currSig!, prevSig!))
                        let isExplicitCut = explicitCuts.contains {
                            $0 > currTime + 1e-4 && $0 <= lastProcessedTime + 1e-4
                        }
                        if isVisualCut || isExplicitCut {
                            let cutOut = backMachine.recordCut(at: currTime)
                            appendStep(cutOut, compressed: &allCompressed, sidecar: &allSidecar)
                            allCuts.append(lastProcessedTime)
                            hitCut = true
                            break
                        }

                        let outcome = try await stepPropagatedFrame(
                            stateMachine: &backMachine,
                            boxTracker: backBoxTracker,
                            prevImage: prevImage,
                            prevPixels: prevPixels,
                            prevBox: prevBox,
                            currFrame: currFrame,
                            width: width,
                            height: height,
                            trackLabel: objectTrack.label,
                            stickySeed: stickySeedInfo,
                            samProvider: samProvider,
                            objectDetectionEngine: objectDetectionEngine,
                            sourceKeyPrefix: sourceKeyPrefix,
                            hooks: hooks
                        )
                        appendStep(outcome.step, compressed: &allCompressed, sidecar: &allSidecar)
                        if let updated = outcome.updatedActive {
                            prevImage = updated.image
                            prevPixels = updated.pixels
                            prevBox = updated.box
                        }
                        prevSig = currSig
                        lastProcessedTime = currTime

                        let frac = min(1.0, max(0.0, (seedFrame.pts.seconds - currTime) / totalSpan))
                        report(AnalysisProgress(
                            fraction: 0.05 + 0.35 * frac,
                            stage: "Tracking object (frame \(allSidecar.count))"
                        ))
                    }
                    if chunkStart <= windowStart + eps { break }
                    chunkEnd = min(chunkStart, lastProcessedTime)
                }

                if !hitCut {
                    let tail = backMachine.finish()
                    appendStep(tail, compressed: &allCompressed, sidecar: &allSidecar)
                }
            }

            // 2. Streaming forward pass from seedFrame -> forwardEnd.
            if seedFrame.pts.seconds < forwardEnd - eps {
                var fwdMachine = ObjectTrackStateMachine(
                    seedBox: seedBox,
                    seedMatte: seedPixels,
                    width: width,
                    height: height,
                    config: hooks.stateMachineConfig
                )
                let fwdBoxTracker = VisionBoxTracker()
                if hooks.trackBox == nil {
                    fwdBoxTracker.prime(on: seedFrame.image, box: seedBox)
                }

                var prevImage = seedFrame.image
                var prevPixels = seedPixels
                var prevBox = seedBox
                var prevSig = seedSig
                var prevTime = seedFrame.pts.seconds
                var hitCut = false

                try await stream.forEachFrame(
                    from: seedFrame.pts.seconds,
                    to: forwardEnd,
                    context: context
                ) { currFrame in
                    let currTime = currFrame.pts.seconds
                    if currTime <= seedFrame.pts.seconds + eps { return true }
                    if forwardExclusive ? (currTime >= forwardEnd - eps) : (currTime > forwardEnd + eps) {
                        return false
                    }
                    hooks.onFrameProcessed?(currTime)

                    let currSig = MaskCutDetector.signature(for: currFrame.image)
                    let isVisualCut = (prevSig != nil && currSig != nil && MaskCutDetector.isCut(prevSig!, currSig!))
                    let isExplicitCut = explicitCuts.contains {
                        $0 > prevTime + 1e-4 && $0 <= currTime + 1e-4
                    }
                    if isVisualCut || isExplicitCut {
                        let cutOut = fwdMachine.recordCut(at: currTime)
                        appendStep(cutOut, compressed: &allCompressed, sidecar: &allSidecar)
                        allCuts.append(currTime)
                        hitCut = true
                        return false
                    }

                    let outcome = try await stepPropagatedFrame(
                        stateMachine: &fwdMachine,
                        boxTracker: fwdBoxTracker,
                        prevImage: prevImage,
                        prevPixels: prevPixels,
                        prevBox: prevBox,
                        currFrame: currFrame,
                        width: width,
                        height: height,
                        trackLabel: objectTrack.label,
                        stickySeed: stickySeedInfo,
                        samProvider: samProvider,
                        objectDetectionEngine: objectDetectionEngine,
                        sourceKeyPrefix: sourceKeyPrefix,
                        hooks: hooks
                    )
                    appendStep(outcome.step, compressed: &allCompressed, sidecar: &allSidecar)
                    if let updated = outcome.updatedActive {
                        prevImage = updated.image
                        prevPixels = updated.pixels
                        prevBox = updated.box
                    }
                    prevSig = currSig
                    prevTime = currTime

                    let frac = min(1.0, max(0.0, (currTime - windowStart) / totalSpan))
                    report(AnalysisProgress(
                        fraction: 0.05 + 0.88 * frac,
                        stage: "Tracking object (frame \(allSidecar.count))"
                    ))
                    return true
                }

                if !hitCut {
                    let tail = fwdMachine.finish()
                    appendStep(tail, compressed: &allCompressed, sidecar: &allSidecar)
                }
            }
        }

        let orderedFrames = deduplicateFrames(allCompressed, eps: eps)
        let orderedSidecar = deduplicateSidecarFrames(allSidecar, eps: eps)
        return IntervalTrackOutput(
            width: width,
            height: height,
            frames: orderedFrames,
            sidecarFrames: orderedSidecar,
            cuts: SmartMaskTracker.deduplicateCuts(allCuts)
        )
    }

    // MARK: - Single-Frame Propagation Step

    private struct ActiveFrameState: Sendable {
        let image: CGImage
        let pixels: [UInt8]
        let box: ObjectBox
    }

    private struct StickySeedInfo: Sendable {
        let prompts: [SmartMaskPrompt]
        let box: ObjectBox
    }

    private static func stickySeedPrompts(for keyframe: ObjectKeyframe) -> StickySeedInfo? {
        guard keyframe.seed == .stickyStroke, !keyframe.stickyStrokes.isEmpty else { return nil }
        let positives = keyframe.stickyStrokes.filter { !$0.erases }
        let erases = keyframe.stickyStrokes.filter { $0.erases }
        guard let derived = ObjectDetectionEngine.stickyPrompts(strokes: positives, eraseStrokes: erases),
              !derived.prompts.isEmpty else {
            return nil
        }
        return StickySeedInfo(prompts: derived.prompts, box: derived.box)
    }

    private static func stepPropagatedFrame(
        stateMachine: inout ObjectTrackStateMachine,
        boxTracker: VisionBoxTracker,
        prevImage: CGImage,
        prevPixels: [UInt8],
        prevBox: ObjectBox,
        currFrame: SmartMaskTracker.DecodedVideoFrame,
        width: Int,
        height: Int,
        trackLabel: String,
        stickySeed: StickySeedInfo?,
        samProvider: SAM2MatteProvider,
        objectDetectionEngine: ObjectDetectionEngine,
        sourceKeyPrefix: String,
        hooks: ObjectTrackHooks
    ) async throws -> (step: ObjectTrackStateMachine.StepResult, updatedActive: ActiveFrameState?) {
        let currTime = currFrame.pts.seconds

        if stateMachine.isLost {
            let lostStep = stateMachine.stepWhileLost(time: currTime)
            guard lostStep.shouldAttemptRedetect else {
                return (lostStep, nil)
            }
            let candidates = try await redetectCandidates(
                in: currFrame,
                predictedBox: lostStep.predictedBox,
                trackLabel: trackLabel,
                width: width,
                height: height,
                boxIoUThreshold: stateMachine.config.resumeBoxIoUThreshold,
                samProvider: samProvider,
                objectDetectionEngine: objectDetectionEngine,
                sourceKeyPrefix: sourceKeyPrefix,
                hooks: hooks
            )
            let resolved = stateMachine.resolveRedetect(
                time: currTime,
                pts: currFrame.pts,
                candidates: candidates
            )
            if !stateMachine.isLost {
                if hooks.trackBox == nil {
                    boxTracker.prime(on: currFrame.image, box: stateMachine.lastGoodBox)
                }
                return (
                    resolved,
                    ActiveFrameState(
                        image: currFrame.image,
                        pixels: stateMachine.lastGoodMatte,
                        box: stateMachine.lastGoodBox
                    )
                )
            }
            return (resolved, nil)
        }

        // 1. Track box from last frame into currFrame via VNTrackObjectRequest (or injected seam).
        let trackedBoxResult: (box: ObjectBox, confidence: Double)
        if let customTrackBox = hooks.trackBox {
            trackedBoxResult = customTrackBox(currTime, currFrame.image, prevBox)
        } else {
            trackedBoxResult = boxTracker.track(in: currFrame.image, fallbackBox: prevBox)
        }
        let trackedBox = trackedBoxResult.box.isValid ? trackedBoxResult.box : prevBox
        let boxConfidence = trackedBoxResult.confidence

        // 2. Compute optical flow (or fallback pixel-shift warp) and measure flow validity.
        let fwdFlow: MaskOpticalFlow.FlowField?
        let bwdFlow: MaskOpticalFlow.FlowField?
        let flowValidOverride: Double?
        if let customFlow = hooks.computeFlow {
            if let provided = customFlow(currTime, prevImage, currFrame.image) {
                fwdFlow = provided.forward
                bwdFlow = provided.backward
                flowValidOverride = provided.validFractionOverride
            } else {
                fwdFlow = nil
                bwdFlow = nil
                flowValidOverride = nil
            }
        } else {
            fwdFlow = MaskOpticalFlow.computeFlow(from: prevImage, to: currFrame.image)
            bwdFlow = MaskOpticalFlow.computeFlow(from: currFrame.image, to: prevImage)
            flowValidOverride = nil
        }

        let warpedMask: [UInt8]
        let flowValidFraction: Double?
        if let bwdFlow {
            warpedMask = MaskOpticalFlow.warpMask(
                prevPixels,
                width: width,
                height: height,
                backwardFlow: bwdFlow,
                forwardFlow: fwdFlow
            )
            if let override = flowValidOverride {
                flowValidFraction = override
            } else if let fwdFlow {
                flowValidFraction = measureFlowValidFraction(
                    foregroundPixels: prevPixels,
                    width: width,
                    height: height,
                    forwardFlow: fwdFlow,
                    backwardFlow: bwdFlow
                )
            } else {
                flowValidFraction = nil
            }
        } else {
            warpedMask = shiftGray8(
                prevPixels,
                width: width,
                height: height,
                fromBox: prevBox,
                toBox: trackedBox
            )
            flowValidFraction = flowValidOverride
        }

        let warpedVsPrevIoU = MaskOpticalFlow.maskIoU(prevPixels, warpedMask)
        let isBad = ObjectTrackStateMachine.isBadSignal(
            boxConfidence: boxConfidence,
            flowValidFraction: flowValidFraction,
            config: stateMachine.config
        )

        // 3. SAM re-prompt on keyframe rule (every 3rd frame or warped-vs-prev IoU < 0.88),
        //    skipped on bad frames so we never snap onto an occluder before entering Lost.
        var nextPixels = warpedMask
        var refinedBox = trackedBox
        var measuredMatteIoU = warpedVsPrevIoU
        var usedSAMKeyframe = false

        if !isBad && stateMachine.needsSAMKeyframe(warpedVsPrevIoU: warpedVsPrevIoU) {
            let prompts = buildKeyframePrompts(
                trackedBox: trackedBox,
                prevPixels: prevPixels,
                width: width,
                height: height,
                forwardFlow: fwdFlow,
                backwardFlow: bwdFlow,
                stickySeed: stickySeed
            )
            if let segmented = try await segmentPropagatedKeyframe(
                prompts: prompts,
                box: trackedBox,
                trackLabel: trackLabel,
                frame: currFrame,
                samProvider: samProvider,
                objectDetectionEngine: objectDetectionEngine,
                sourceKeyPrefix: sourceKeyPrefix
            ) {
                nextPixels = segmented
                measuredMatteIoU = MaskOpticalFlow.maskIoU(warpedMask, segmented)
                usedSAMKeyframe = true
                if let tight = ObjectDetectionEngine.boundingBox(
                    ofGray8: segmented,
                    width: width,
                    height: height,
                    threshold: 128
                ) {
                    refinedBox = tight
                }
                if hooks.trackBox == nil {
                    boxTracker.prime(on: currFrame.image, box: refinedBox)
                }
            } else {
                nextPixels = guidedSnap(warpedMask, width: width, height: height, guide: currFrame.image)
                measuredMatteIoU = MaskOpticalFlow.maskIoU(prevPixels, nextPixels)
            }
        } else if !isBad {
            nextPixels = guidedSnap(warpedMask, width: width, height: height, guide: currFrame.image)
            measuredMatteIoU = MaskOpticalFlow.maskIoU(prevPixels, nextPixels)
        }

        let step = stateMachine.stepActive(
            time: currTime,
            pts: currFrame.pts,
            boxConfidence: boxConfidence,
            flowValidFraction: flowValidFraction,
            matteIoU: measuredMatteIoU,
            box: refinedBox,
            pixels: nextPixels,
            usedSAMKeyframe: usedSAMKeyframe
        )
        let updated: ActiveFrameState? = stateMachine.isLost
            ? nil
            : ActiveFrameState(image: currFrame.image, pixels: nextPixels, box: refinedBox)
        return (step, updated)
    }

    // MARK: - Segmentation & Re-Detection Helpers

    private static func segmentSeedKeyframe(
        keyframe: ObjectKeyframe,
        trackLabel: String,
        frame: SmartMaskTracker.DecodedVideoFrame,
        samProvider: SAM2MatteProvider,
        objectDetectionEngine: ObjectDetectionEngine,
        sourceKeyPrefix: String
    ) async throws -> [UInt8] {
        let prompts = SmartMaskResolver.objectPrompts(for: keyframe)
        let timeMS = Int64((frame.pts.seconds * 1000.0).rounded())
        let imageKey = "\(sourceKeyPrefix)#\(timeMS)"

        if !prompts.isEmpty {
            do {
                let result = try await samProvider.matte(
                    prompts: prompts,
                    image: frame.image,
                    imageCacheKey: imageKey
                )
                if let bytes = SmartMatteRefinement.extractGray8(from: result.image) {
                    return bytes
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
        }

        // Fallback to ObjectDetectionEngine when SAM is unavailable.
        do {
            let fallback: SmartMatteResult
            if keyframe.seed == .stickyStroke && !keyframe.stickyStrokes.isEmpty {
                let positives = keyframe.stickyStrokes.filter { !$0.erases }
                let erases = keyframe.stickyStrokes.filter { $0.erases }
                fallback = try await objectDetectionEngine.segmentSticky(
                    strokes: positives,
                    eraseStrokes: erases,
                    in: frame.image
                )
            } else {
                let validTime = (frame.pts.seconds.isFinite && frame.pts.seconds >= 0) ? frame.pts.seconds : nil
                let detected = DetectedObject(
                    label: trackLabel,
                    confidence: ObjectDetectionEngine.foregroundInstanceConfidenceHint,
                    bounds: keyframe.bounds,
                    sourceTime: validTime,
                    instanceIndex: nil
                )
                fallback = try await objectDetectionEngine.segment(object: detected, in: frame.image)
            }
            if let bytes = SmartMatteRefinement.extractGray8(from: fallback.image) {
                return bytes
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }
        return [UInt8](repeating: 0, count: frame.image.width * frame.image.height)
    }

    private static func segmentPropagatedKeyframe(
        prompts: [SmartMaskPrompt],
        box: ObjectBox,
        trackLabel: String,
        frame: SmartMaskTracker.DecodedVideoFrame,
        samProvider: SAM2MatteProvider,
        objectDetectionEngine: ObjectDetectionEngine,
        sourceKeyPrefix: String
    ) async throws -> [UInt8]? {
        let timeMS = Int64((frame.pts.seconds * 1000.0).rounded())
        let imageKey = "\(sourceKeyPrefix)#\(timeMS)"

        if !prompts.isEmpty {
            do {
                let result = try await samProvider.matte(
                    prompts: prompts,
                    image: frame.image,
                    imageCacheKey: imageKey
                )
                if let bytes = SmartMatteRefinement.extractGray8(from: result.image) {
                    return bytes
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
        }

        do {
            let validTime = (frame.pts.seconds.isFinite && frame.pts.seconds >= 0) ? frame.pts.seconds : nil
            let probe = DetectedObject(
                label: trackLabel,
                confidence: ObjectDetectionEngine.foregroundInstanceConfidenceHint,
                bounds: box,
                sourceTime: validTime,
                instanceIndex: nil
            )
            let fallback = try await objectDetectionEngine.segment(object: probe, in: frame.image)
            if !fallback.isEmpty, let bytes = SmartMatteRefinement.extractGray8(from: fallback.image) {
                return bytes
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }
        return nil
    }

    private static func buildKeyframePrompts(
        trackedBox: ObjectBox,
        prevPixels: [UInt8],
        width: Int,
        height: Int,
        forwardFlow: MaskOpticalFlow.FlowField?,
        backwardFlow: MaskOpticalFlow.FlowField?,
        stickySeed: StickySeedInfo?
    ) -> [SmartMaskPrompt] {
        var prompts: [SmartMaskPrompt] = []
        if trackedBox.isValid {
            prompts.append(SmartMaskPrompt(kind: .box(
                x: trackedBox.x,
                y: trackedBox.y,
                width: trackedBox.width,
                height: trackedBox.height
            )))
        }

        if let stickySeed, stickySeed.box.isValid, trackedBox.isValid {
            let dx = (trackedBox.x + trackedBox.width * 0.5) - (stickySeed.box.x + stickySeed.box.width * 0.5)
            let dy = (trackedBox.y + trackedBox.height * 0.5) - (stickySeed.box.y + stickySeed.box.height * 0.5)
            for prompt in stickySeed.prompts {
                if case let .point(x, y, positive) = prompt.kind {
                    let nx = min(1.0, max(0.0, x + dx))
                    let ny = min(1.0, max(0.0, y + dy))
                    let moved = SmartMaskPrompt(kind: .point(x: nx, y: ny, positive: positive))
                    if moved.isValid {
                        prompts.append(moved)
                    }
                }
            }
        } else if let forwardFlow,
                  let sampled = MaskOpticalFlow.samplePrompts(from: prevPixels, width: width, height: height) {
            let pointPrompts = sampled.prompts.filter {
                if case .point = $0.kind { return true }
                return false
            }
            let warped = MaskOpticalFlow.warpPrompts(
                pointPrompts,
                forward: forwardFlow,
                backward: backwardFlow,
                width: width,
                height: height
            )
            prompts.append(contentsOf: warped.prompts.filter { $0.isValid })
        }

        let hasPositivePoint = prompts.contains {
            if case .point(_, _, true) = $0.kind { return true }
            return false
        }
        if !hasPositivePoint, trackedBox.isValid {
            let cx = min(1.0, max(0.0, trackedBox.x + trackedBox.width * 0.5))
            let cy = min(1.0, max(0.0, trackedBox.y + trackedBox.height * 0.5))
            let center = SmartMaskPrompt(kind: .point(x: cx, y: cy, positive: true))
            if center.isValid {
                prompts.append(center)
            }
        }

        return SmartMaskTracker.capPromptsToTokenBudget(prompts)
    }

    private static func redetectCandidates(
        in frame: SmartMaskTracker.DecodedVideoFrame,
        predictedBox: ObjectBox,
        trackLabel: String,
        width: Int,
        height: Int,
        boxIoUThreshold: Double,
        samProvider: SAM2MatteProvider,
        objectDetectionEngine: ObjectDetectionEngine,
        sourceKeyPrefix: String,
        hooks: ObjectTrackHooks
    ) async throws -> [ObjectTrackStateMachine.RedetectCandidate] {
        if let customRedetect = hooks.redetect {
            return try await customRedetect(frame.pts.seconds, frame.image, predictedBox)
        }

        let validTime = (frame.pts.seconds.isFinite && frame.pts.seconds >= 0) ? frame.pts.seconds : nil
        let detections: [DetectedObject]
        do {
            detections = try await objectDetectionEngine.detect(in: frame.image, at: validTime)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            detections = []
        }

        let matched = detections
            .compactMap { det -> (det: DetectedObject, iou: Double)? in
                let iou = ObjectDetectionMerge.iou(det.bounds, predictedBox)
                return iou >= boxIoUThreshold ? (det, iou) : nil
            }
            .sorted { $0.iou > $1.iou }
            .prefix(3)

        var candidates: [ObjectTrackStateMachine.RedetectCandidate] = []
        for entry in matched {
            let det = entry.det
            let prompts = boxAndCenterPrompts(for: det.bounds)
            if let pixels = try await segmentPropagatedKeyframe(
                prompts: prompts,
                box: det.bounds,
                trackLabel: det.label,
                frame: frame,
                samProvider: samProvider,
                objectDetectionEngine: objectDetectionEngine,
                sourceKeyPrefix: sourceKeyPrefix
            ) {
                let tightBox = ObjectDetectionEngine.boundingBox(
                    ofGray8: pixels,
                    width: width,
                    height: height,
                    threshold: 128
                ) ?? det.bounds
                candidates.append(ObjectTrackStateMachine.RedetectCandidate(
                    box: tightBox,
                    confidence: det.confidence,
                    pixels: pixels
                ))
            }
        }

        if candidates.isEmpty, predictedBox.isValid {
            let probe = DetectedObject(
                label: trackLabel,
                confidence: ObjectDetectionEngine.foregroundInstanceConfidenceHint,
                bounds: predictedBox,
                sourceTime: validTime,
                instanceIndex: nil
            )
            do {
                let seg = try await objectDetectionEngine.segment(object: probe, in: frame.image)
                if !seg.isEmpty,
                   let pixels = SmartMatteRefinement.extractGray8(from: seg.image),
                   let tightBox = ObjectDetectionEngine.boundingBox(
                       ofGray8: pixels,
                       width: width,
                       height: height,
                       threshold: 128
                   ) {
                    candidates.append(ObjectTrackStateMachine.RedetectCandidate(
                        box: tightBox,
                        confidence: probe.confidence,
                        pixels: pixels
                    ))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
        }

        return candidates
    }

    private static func boxAndCenterPrompts(for box: ObjectBox) -> [SmartMaskPrompt] {
        guard box.isValid else { return [] }
        let cx = min(1.0, max(0.0, box.x + box.width * 0.5))
        let cy = min(1.0, max(0.0, box.y + box.height * 0.5))
        return [
            SmartMaskPrompt(kind: .box(x: box.x, y: box.y, width: box.width, height: box.height)),
            SmartMaskPrompt(kind: .point(x: cx, y: cy, positive: true)),
        ]
    }

    private static func guidedSnap(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        guide: CGImage
    ) -> [UInt8] {
        if let cg = SmartMatteResult.makeGray8Image(pixels: pixels, width: width, height: height),
           let snapped = MaskEdgeRefinement.applyGuidedFilter(to: cg, guide: guide),
           let snappedBytes = SmartMatteRefinement.extractGray8(from: snapped) {
            return snappedBytes
        }
        return pixels
    }

    // MARK: - Merge, Coverage & Deduplication Helpers

    private static func appendStep(
        _ step: ObjectTrackStateMachine.StepResult,
        compressed: inout [MaskTrackCompressedFrame],
        sidecar: inout [ObjectTrackFrameConfidence]
    ) {
        for frame in step.committedFrames {
            compressed.append(MaskTrackStore.compressFrame(
                pts: frame.pts,
                shotIndex: 0,
                pixels: frame.pixels
            ))
        }
        sidecar.append(contentsOf: step.sidecarRecords)
    }

    private static func mergeOutput(
        newOutput: IntervalTrackOutput,
        existingTrack: MaskTrackHandle?,
        existingSidecar: ObjectTrackSidecar?,
        replaceStart: Double,
        replaceEnd: Double,
        exclusiveEnd: Bool,
        nominalFrameDuration: Double
    ) -> (
        frames: [MaskTrackCompressedFrame],
        sidecarFrames: [ObjectTrackFrameConfidence],
        cuts: [Double],
        ranges: [MaskTrackRange]
    ) {
        let eps = max(1e-4, 0.25 * nominalFrameDuration)

        func isReplaced(_ t: Double) -> Bool {
            let afterStart = t >= replaceStart - eps
            let beforeEnd = exclusiveEnd
                ? (t < replaceEnd - eps)
                : (t <= replaceEnd + eps)
            return afterStart && beforeEnd
        }

        var combinedFrames: [MaskTrackCompressedFrame] = []
        if let existingTrack,
           existingTrack.width == newOutput.width,
           existingTrack.height == newOutput.height {
            combinedFrames.reserveCapacity(existingTrack.frameCount + newOutput.frames.count)
            for i in 0..<existingTrack.frameCount {
                let t = existingTrack.records[i].seconds
                if !isReplaced(t), let raw = existingTrack.rawCompressedFrame(at: i) {
                    combinedFrames.append(raw)
                }
            }
        }
        combinedFrames.append(contentsOf: newOutput.frames)
        let dedupedFrames = deduplicateFrames(combinedFrames, eps: eps)

        var combinedSidecar: [ObjectTrackFrameConfidence] = []
        if let existingSidecar {
            combinedSidecar.reserveCapacity(existingSidecar.frames.count + newOutput.sidecarFrames.count)
            for entry in existingSidecar.frames where !isReplaced(entry.time) {
                combinedSidecar.append(entry)
            }
        }
        combinedSidecar.append(contentsOf: newOutput.sidecarFrames)
        let dedupedSidecar = deduplicateSidecarFrames(combinedSidecar, eps: eps)

        var combinedCuts: [Double] = []
        if let existingTrack {
            combinedCuts.append(contentsOf: existingTrack.cutsDetected.filter { !isReplaced($0) })
        }
        combinedCuts.append(contentsOf: newOutput.cuts)
        let mergedCuts = SmartMaskTracker.deduplicateCuts(combinedCuts)

        let ranges = coverageRanges(
            from: dedupedFrames,
            sidecarFrames: dedupedSidecar,
            nominalFrameDuration: nominalFrameDuration
        )
        return (dedupedFrames, dedupedSidecar, mergedCuts, ranges)
    }

    /// Computes contiguous `.lmask` coverage ranges, breaking cleanly across any Lost span,
    /// cut frame, or frame-timestamp gap larger than `1.5 * nominalFrameDuration`.
    static func coverageRanges(
        from frames: [MaskTrackCompressedFrame],
        sidecarFrames: [ObjectTrackFrameConfidence],
        nominalFrameDuration: Double
    ) -> [MaskTrackRange] {
        guard !frames.isEmpty else { return [] }
        let sorted = frames.sorted { $0.pts < $1.pts }
        let gapTimes = sidecarFrames
            .filter { ($0.state == .lost || $0.state == .cut) && $0.time.isFinite }
            .map { $0.time }
            .sorted()
        let maxStep = max(1e-3, 1.5 * nominalFrameDuration)

        var ranges: [MaskTrackRange] = []
        var rangeStart = sorted[0].pts.seconds
        var prevTime = rangeStart

        for i in 1..<sorted.count {
            let currTime = sorted[i].pts.seconds
            let hasInterveningGap = gapTimes.contains { $0 > prevTime + 1e-5 && $0 < currTime - 1e-5 }
            if currTime - prevTime > maxStep || hasInterveningGap {
                ranges.append(MaskTrackRange(start: rangeStart, end: prevTime))
                rangeStart = currTime
            }
            prevTime = currTime
        }
        ranges.append(MaskTrackRange(start: rangeStart, end: prevTime))
        return ranges
    }

    private static func deduplicateFrames(
        _ frames: [MaskTrackCompressedFrame],
        eps: Double
    ) -> [MaskTrackCompressedFrame] {
        // Stable sort keeping later (newer) entries when timestamps match within eps.
        let indexed = frames.enumerated().sorted { lhs, rhs in
            let lt = lhs.element.pts.seconds
            let rt = rhs.element.pts.seconds
            if abs(lt - rt) > eps { return lt < rt }
            return lhs.offset < rhs.offset
        }
        var out: [MaskTrackCompressedFrame] = []
        out.reserveCapacity(indexed.count)
        for (_, frame) in indexed {
            if let last = out.last, abs(frame.pts.seconds - last.pts.seconds) <= eps {
                out[out.count - 1] = frame
            } else {
                out.append(frame)
            }
        }
        return out
    }

    private static func deduplicateSidecarFrames(
        _ frames: [ObjectTrackFrameConfidence],
        eps: Double
    ) -> [ObjectTrackFrameConfidence] {
        let indexed = frames
            .filter { $0.time.isFinite }
            .enumerated()
            .sorted { lhs, rhs in
                if abs(lhs.element.time - rhs.element.time) > eps {
                    return lhs.element.time < rhs.element.time
                }
                return lhs.offset < rhs.offset
            }
        var out: [ObjectTrackFrameConfidence] = []
        out.reserveCapacity(indexed.count)
        for (_, frame) in indexed {
            if let last = out.last, abs(frame.time - last.time) <= eps {
                out[out.count - 1] = frame
            } else {
                out.append(frame)
            }
        }
        return out
    }

    private static func sidecarCovers(
        _ sidecar: ObjectTrackSidecar,
        rangeStart: Double,
        rangeEnd: Double,
        tolerance: Double = 0.1
    ) -> Bool {
        guard let first = sidecar.frames.first?.time,
              let last = sidecar.frames.last?.time,
              first.isFinite, last.isFinite else {
            return false
        }
        return first <= rangeStart + tolerance && last >= rangeEnd - tolerance
    }
}

// MARK: - Vision Box Tracker Wrapper

/// Serial wrapper around Vision's non-`Sendable` `VNSequenceRequestHandler` and
/// `VNDetectedObjectObservation` so `ObjectTracker` stays strictly Swift 6 concurrency-safe.
private final class VisionBoxTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var handler = VNSequenceRequestHandler()
    private var lastObservation: VNDetectedObjectObservation?

    func prime(on image: CGImage, box: ObjectBox) {
        lock.withLock {
            let freshHandler = VNSequenceRequestHandler()
            let visionRect = ObjectTracker.visionBoundingBox(from: box)
            let initial = VNDetectedObjectObservation(boundingBox: visionRect)
            let request = VNTrackObjectRequest(detectedObjectObservation: initial)
            request.revision = VNTrackObjectRequestRevision2
            request.trackingLevel = .accurate
            if (try? freshHandler.perform([request], on: image, orientation: .up)) != nil,
               let obs = request.results?.first as? VNDetectedObjectObservation {
                self.handler = freshHandler
                self.lastObservation = obs
            } else {
                self.handler = freshHandler
                self.lastObservation = initial
            }
        }
    }

    func track(in image: CGImage, fallbackBox: ObjectBox) -> (box: ObjectBox, confidence: Double) {
        lock.withLock {
            guard let observation = lastObservation else {
                return (fallbackBox, 0.0)
            }
            let request = VNTrackObjectRequest(detectedObjectObservation: observation)
            request.revision = VNTrackObjectRequestRevision2
            request.trackingLevel = .accurate
            do {
                try handler.perform([request], on: image, orientation: .up)
            } catch {
                return (fallbackBox, 0.0)
            }
            guard let next = request.results?.first as? VNDetectedObjectObservation,
                  let topLeft = ObjectDetectionEngine.topLeftBox(fromVisionBoundingBox: next.boundingBox) else {
                return (fallbackBox, 0.0)
            }
            lastObservation = next
            let conf = Double(next.confidence)
            let clampedConf = conf.isFinite ? min(1.0, max(0.0, conf)) : 0.0
            return (topLeft, clampedConf)
        }
    }
}
