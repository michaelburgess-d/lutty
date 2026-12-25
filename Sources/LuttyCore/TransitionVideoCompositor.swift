@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os

/// Dual-branch pixel buffers and transition metadata captured by `TransitionVideoCompositor`
/// during an overlapping transition interval for zero-copy consumption by `Viewer`.
public struct TransitionFramePayload: @unchecked Sendable {
    public let editedTime: Double
    public let outgoingPixelBuffer: CVPixelBuffer
    public let incomingPixelBuffer: CVPixelBuffer
    public let outgoingSectionID: UUID
    public let incomingSectionID: UUID
    public let transition: TimelineTransition
    public let progress: Double

    public init(
        editedTime: Double,
        outgoingPixelBuffer: CVPixelBuffer,
        incomingPixelBuffer: CVPixelBuffer,
        outgoingSectionID: UUID,
        incomingSectionID: UUID,
        transition: TimelineTransition,
        progress: Double
    ) {
        self.editedTime = editedTime
        self.outgoingPixelBuffer = outgoingPixelBuffer
        self.incomingPixelBuffer = incomingPixelBuffer
        self.outgoingSectionID = outgoingSectionID
        self.incomingSectionID = incomingSectionID
        self.transition = transition
        self.progress = progress
    }
}

/// Lock-protected single-slot mailbox (`os_unfair_lock` via `OSAllocatedUnfairLock`) transferring
/// the latest dual-branch transition frame payload from `TransitionVideoCompositor` to `Viewer`.
public final class TransitionFrameMailbox: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<TransitionFramePayload?>(initialState: nil)

    public init() {}

    public func store(_ payload: TransitionFramePayload?) {
        state.withLock { $0 = payload }
    }

    public func latest() -> TransitionFramePayload? {
        state.withLock { $0 }
    }

    public func latest(near editedTime: Double, tolerance: Double = 0.05) -> TransitionFramePayload? {
        guard editedTime.isFinite, tolerance.isFinite, tolerance >= 0 else { return nil }
        return state.withLock { payload in
            guard let payload, abs(payload.editedTime - editedTime) <= tolerance else { return nil }
            return payload
        }
    }

    public func clear() {
        state.withLock { $0 = nil }
    }
}

/// Custom video composition instruction describing either a single-track zero-copy passthrough
/// interval or a dual-track A/B transition overlap interval.
public final class TransitionVideoCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing: Bool = false
    public let containsTweening: Bool
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID

    public let outgoingTrackID: CMPersistentTrackID
    public let incomingTrackID: CMPersistentTrackID?
    public let outgoingSectionID: UUID
    public let incomingSectionID: UUID?
    public let transition: TimelineTransition?
    public let mailbox: TransitionFrameMailbox?

    /// Single-track passthrough interval (zero compositor overhead).
    public init(
        passthroughTrackID: CMPersistentTrackID,
        sectionID: UUID,
        timeRange: CMTimeRange,
        mailbox: TransitionFrameMailbox? = nil
    ) {
        self.timeRange = timeRange
        self.containsTweening = false
        self.requiredSourceTrackIDs = [NSNumber(value: passthroughTrackID)]
        self.passthroughTrackID = passthroughTrackID
        self.outgoingTrackID = passthroughTrackID
        self.incomingTrackID = nil
        self.outgoingSectionID = sectionID
        self.incomingSectionID = nil
        self.transition = nil
        self.mailbox = mailbox
        super.init()
    }

    /// Dual-track transition overlap interval routed through `TransitionVideoCompositor`.
    public init(
        timeRange: CMTimeRange,
        outgoingTrackID: CMPersistentTrackID,
        incomingTrackID: CMPersistentTrackID,
        outgoingSectionID: UUID,
        incomingSectionID: UUID,
        transition: TimelineTransition,
        mailbox: TransitionFrameMailbox
    ) {
        self.timeRange = timeRange
        self.containsTweening = true
        self.requiredSourceTrackIDs = [
            NSNumber(value: outgoingTrackID),
            NSNumber(value: incomingTrackID),
        ]
        self.passthroughTrackID = kCMPersistentTrackID_Invalid
        self.outgoingTrackID = outgoingTrackID
        self.incomingTrackID = incomingTrackID
        self.outgoingSectionID = outgoingSectionID
        self.incomingSectionID = incomingSectionID
        self.transition = transition
        self.mailbox = mailbox
        super.init()
    }
}

/// Zero-copy `AVVideoCompositing` compositor that captures both A & B branch `CVPixelBuffer`s
/// during transition windows into `TransitionFrameMailbox` and passes through the primary frame.
public final class TransitionVideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let supportedPixelFormats: [OSType] = [
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_32BGRA,
        kCVPixelFormatType_64RGBAHalf,
    ]

    private let renderContextLock = OSAllocatedUnfairLock<AVVideoCompositionRenderContext?>(initialState: nil)

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: Self.supportedPixelFormats,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: Self.supportedPixelFormats,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    public var supportsWideColorSourceFrames: Bool { true }
    public var supportsHDRSourceFrames: Bool { true }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderContextLock.withLock { $0 = newRenderContext }
    }

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? TransitionVideoCompositionInstruction else {
            if let fallback = request.renderContext.newPixelBuffer() {
                request.finish(withComposedVideoFrame: fallback)
            } else {
                request.finish(with: LuttyError.message("Unexpected video composition instruction."))
            }
            return
        }

        if let incomingTrackID = instruction.incomingTrackID,
           let incomingSectionID = instruction.incomingSectionID,
           let transition = instruction.transition {
            let span = instruction.timeRange.duration.seconds
            let rawProgress = span > 0
                ? (request.compositionTime - instruction.timeRange.start).seconds / span
                : 0.5
            let progress = min(1.0, max(0.0, rawProgress.isFinite ? rawProgress : 0.5))

            let outBuffer = request.sourceFrame(byTrackID: instruction.outgoingTrackID)
            let inBuffer = request.sourceFrame(byTrackID: incomingTrackID)

            if let outBuffer, let inBuffer {
                let payload = TransitionFramePayload(
                    editedTime: request.compositionTime.seconds,
                    outgoingPixelBuffer: outBuffer,
                    incomingPixelBuffer: inBuffer,
                    outgoingSectionID: instruction.outgoingSectionID,
                    incomingSectionID: incomingSectionID,
                    transition: transition,
                    progress: progress
                )
                instruction.mailbox?.store(payload)
                let primary = progress >= 0.5 ? inBuffer : outBuffer
                request.finish(withComposedVideoFrame: primary)
                return
            }

            if let fallback = (progress >= 0.5 ? (inBuffer ?? outBuffer) : (outBuffer ?? inBuffer)) {
                instruction.mailbox?.clear()
                request.finish(withComposedVideoFrame: fallback)
                return
            }

            request.finish(with: LuttyError.message("Missing source frame for transition playback."))
            return
        }

        instruction.mailbox?.clear()
        if let primary = request.sourceFrame(byTrackID: instruction.outgoingTrackID) {
            request.finish(withComposedVideoFrame: primary)
        } else if let blank = request.renderContext.newPixelBuffer() {
            request.finish(withComposedVideoFrame: blank)
        } else {
            request.finish(with: LuttyError.message("Missing source frame for passthrough playback."))
        }
    }

    /// Builds an alternating dual-track A/B `AVMutableComposition` and matching `AVMutableVideoComposition`
    /// wired to `TransitionVideoCompositor` and `mailbox`.
    ///
    /// Returns `nil` when `edits` has no active video transitions so single-track playback keeps zero overhead.
    public static func buildDualTrackPreviewComposition(
        from asset: AVAsset,
        edits: TimelineEdits,
        duration: Double,
        mailbox: TransitionFrameMailbox
    ) async throws -> (AVMutableComposition, AVMutableVideoComposition)? {
        guard edits.hasTransitions else { return nil }

        let loadedDuration = try await asset.load(.duration)
        let sourceDuration: CMTime
        if TimelineTimeMath.isTimelineTime(loadedDuration), loadedDuration > .zero {
            sourceDuration = loadedDuration
        } else if duration.isFinite, duration > 0 {
            sourceDuration = TimelineEdits.roundedTime(duration)
        } else {
            return nil
        }

        guard let primaryVideo = try await asset.loadTracks(withMediaType: .video).first else {
            return nil
        }

        let segments: [TimelineSegment]
        if asset is AVURLAsset, !edits.hasRetimeEdits {
            segments = try await edits.snappedSegments(sourceDuration: sourceDuration, track: primaryVideo)
        } else {
            segments = edits.segments(sourceDuration: sourceDuration)
        }

        let activeVideoTransitions = edits
            .resolvedTransitions(segments: segments, sourceDuration: sourceDuration)
            .filter { $0.effectiveDuration > 1e-6 }
        guard !activeVideoTransitions.isEmpty else { return nil }

        let transitionByIncomingID = Dictionary(
            activeVideoTransitions.map { ($0.incomingSectionID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let transitionByOutgoingID = Dictionary(
            activeVideoTransitions.map { ($0.outgoingSectionID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        let composition = AVMutableComposition()
        guard let trackA = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ),
              let trackB = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw LuttyError.message("Could not create dual-track preview video tracks.")
        }

        let (videoTimeRange, videoScale, videoEnabled, videoLang, videoExtLang, preferredTransform, naturalSize, minFrameDuration, nominalFrameRate) = try await primaryVideo.load(
            .timeRange,
            .naturalTimeScale,
            .isEnabled,
            .languageCode,
            .extendedLanguageTag,
            .preferredTransform,
            .naturalSize,
            .minFrameDuration,
            .nominalFrameRate
        )
        let primaryVideoSegments = try await primaryVideo.load(.segments)
        let leadingSpan = LeadingPicture.span(
            of: primaryVideo,
            timeRange: videoTimeRange,
            segments: primaryVideoSegments,
            minFrameDuration: minFrameDuration,
            nominalFrameRate: nominalFrameRate
        )

        for track in [trackA, trackB] {
            track.naturalTimeScale = videoScale
            track.isEnabled = videoEnabled
            track.languageCode = videoLang
            track.extendedLanguageTag = videoExtLang
            track.preferredTransform = preferredTransform
        }

        var trackBySegmentID: [UUID: AVMutableCompositionTrack] = [:]
        var playableOrdinal = 0
        for segment in segments where !segment.isGap {
            let track = (playableOrdinal % 2 == 0) ? trackA : trackB
            playableOrdinal += 1
            trackBySegmentID[segment.id] = track

            let leftHalfSeconds = (transitionByIncomingID[segment.id]?.effectiveDuration ?? 0) * 0.5
            let rightHalfSeconds = (transitionByOutgoingID[segment.id]?.effectiveDuration ?? 0) * 0.5
            let leftHalf = leftHalfSeconds > 0 ? TimelineEdits.roundedTime(leftHalfSeconds) : .zero
            let rightHalf = rightHalfSeconds > 0 ? TimelineEdits.roundedTime(rightHalfSeconds) : .zero

            let extTargetStart = max(.zero, segment.startTime - leftHalf)
            let extTargetEnd = segment.endTime + rightHalf
            let extTargetDuration = extTargetEnd - extTargetStart
            guard extTargetDuration > .zero else { continue }

            if segment.kind == .freeze {
                let frameStep = (minFrameDuration.isNumeric && minFrameDuration > .zero)
                    ? minFrameDuration
                    : CMTime(value: 1, timescale: 30)
                let srcStart = min(max(videoTimeRange.start, segment.sourceStartTime), max(videoTimeRange.start, videoTimeRange.end - frameStep))
                let srcDur = min(frameStep, max(.zero, videoTimeRange.end - srcStart))
                guard srcDur > .zero else { continue }
                try track.insertTimeRange(CMTimeRange(start: srcStart, duration: srcDur), of: primaryVideo, at: extTargetStart)
                if srcDur != extTargetDuration {
                    track.scaleTimeRange(CMTimeRange(start: extTargetStart, duration: srcDur), toDuration: extTargetDuration)
                }
            } else {
                let headRate = ResolvedTransitionSpan.incomingHeadPlaybackRate(for: segment)
                let tailRate = ResolvedTransitionSpan.outgoingTailPlaybackRate(for: segment)
                let sourceLeftExtension = leftHalfSeconds > 0 ? TimelineEdits.roundedTime(leftHalfSeconds * headRate) : .zero
                let sourceRightExtension = rightHalfSeconds > 0 ? TimelineEdits.roundedTime(rightHalfSeconds * tailRate) : .zero

                let rawSourceStart = max(videoTimeRange.start, segment.sourceStartTime - sourceLeftExtension)
                let rawSourceEnd = min(videoTimeRange.end, segment.sourceEndTime + sourceRightExtension)
                let srcRange = CMTimeRange(start: rawSourceStart, end: rawSourceEnd).intersection(videoTimeRange)
                guard srcRange.isValid, srcRange.duration > .zero else { continue }

                if extTargetStart == .zero, segment.sourceStartTime == .zero, sourceLeftExtension == .zero,
                   let leadingSpan {
                    let firstEnd = min(leadingSpan.firstEnd, srcRange.end)
                    let targetFirstEnd = min(segment.editedTime(forSourceTime: firstEnd), extTargetEnd)
                    if firstEnd > leadingSpan.firstStart, targetFirstEnd > .zero {
                        let firstRange = CMTimeRange(start: leadingSpan.firstStart, end: firstEnd)
                        try track.insertTimeRange(firstRange, of: primaryVideo, at: .zero)
                        let insertedEnd = track.segments.last?.timeMapping.target.end ?? .zero
                        if insertedEnd > .zero, targetFirstEnd != insertedEnd {
                            track.scaleTimeRange(CMTimeRange(start: .zero, duration: insertedEnd), toDuration: targetFirstEnd)
                        }
                        if firstEnd < srcRange.end {
                            let tailRange = CMTimeRange(start: firstEnd, end: srcRange.end)
                            let tailTargetStart = track.segments.last?.timeMapping.target.end ?? targetFirstEnd
                            let tailTargetDuration = extTargetEnd - tailTargetStart
                            if tailRange.duration > .zero, tailTargetDuration > .zero {
                                try track.insertTimeRange(tailRange, of: primaryVideo, at: tailTargetStart)
                                if abs((tailRange.duration - tailTargetDuration).seconds) > 1e-6 {
                                    track.scaleTimeRange(
                                        CMTimeRange(start: tailTargetStart, duration: tailRange.duration),
                                        toDuration: tailTargetDuration
                                    )
                                }
                            }
                        }
                        continue
                    }
                }

                try track.insertTimeRange(srcRange, of: primaryVideo, at: extTargetStart)
                if abs((srcRange.duration - extTargetDuration).seconds) > 1e-6 {
                    track.scaleTimeRange(CMTimeRange(start: extTargetStart, duration: srcRange.duration), toDuration: extTargetDuration)
                }
            }
        }

        // Preserve audio tracks on the edited timeline so playback audio remains aligned with cut boundaries.
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        for sourceAudio in audioTracks {
            guard let compAudio = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }
            let (audioRange, audioScale, audioEnabled, audioLang, audioExtLang) = try await sourceAudio.load(
                .timeRange,
                .naturalTimeScale,
                .isEnabled,
                .languageCode,
                .extendedLanguageTag
            )
            compAudio.naturalTimeScale = audioScale
            compAudio.isEnabled = audioEnabled
            compAudio.languageCode = audioLang
            compAudio.extendedLanguageTag = audioExtLang

            for segment in segments where !segment.isGap && segment.kind == .clip {
                let available = CMTimeRange(start: segment.sourceStartTime, end: segment.sourceEndTime).intersection(audioRange)
                guard available.isValid, available.duration > .zero else { continue }
                let insertion = segment.editedTime(forSourceTime: available.start)
                let targetDuration = min(available.duration, max(.zero, segment.endTime - insertion))
                guard targetDuration > .zero else { continue }
                try compAudio.insertTimeRange(
                    CMTimeRange(start: available.start, duration: targetDuration),
                    of: sourceAudio,
                    at: insertion
                )
            }
        }

        if let urlAsset = asset as? AVURLAsset {
            MediaFormats.retainVideoLease(from: urlAsset, in: composition)
        }

        // Build contiguous, non-overlapping instructions across [0, editedDuration].
        guard let editedDuration = segments.last?.endTime, editedDuration > .zero else { return nil }
        var instructions: [TransitionVideoCompositionInstruction] = []
        for segment in segments {
            if segment.isGap {
                let range = CMTimeRange(start: segment.startTime, end: segment.endTime)
                if range.duration > .zero {
                    instructions.append(TransitionVideoCompositionInstruction(
                        passthroughTrackID: trackA.trackID,
                        sectionID: segment.id,
                        timeRange: range,
                        mailbox: mailbox
                    ))
                }
                continue
            }

            let segTrackID = trackBySegmentID[segment.id]?.trackID ?? trackA.trackID
            let leftSpan = transitionByIncomingID[segment.id]
            let rightSpan = transitionByOutgoingID[segment.id]
            let leftHalf = leftSpan.map { TimelineEdits.roundedTime($0.effectiveDuration * 0.5) } ?? .zero
            let rightHalf = rightSpan.map { TimelineEdits.roundedTime($0.effectiveDuration * 0.5) } ?? .zero

            let passStart = min(segment.endTime, segment.startTime + leftHalf)
            let passEnd = max(passStart, segment.endTime - rightHalf)
            if passEnd > passStart {
                instructions.append(TransitionVideoCompositionInstruction(
                    passthroughTrackID: segTrackID,
                    sectionID: segment.id,
                    timeRange: CMTimeRange(start: passStart, end: passEnd),
                    mailbox: mailbox
                ))
            }

            if let rightSpan,
               let nextTrackID = trackBySegmentID[rightSpan.incomingSectionID]?.trackID {
                let transStart = max(.zero, segment.endTime - rightHalf)
                let transEnd = min(editedDuration, segment.endTime + rightHalf)
                if transEnd > transStart {
                    instructions.append(TransitionVideoCompositionInstruction(
                        timeRange: CMTimeRange(start: transStart, end: transEnd),
                        outgoingTrackID: segTrackID,
                        incomingTrackID: nextTrackID,
                        outgoingSectionID: segment.id,
                        incomingSectionID: rightSpan.incomingSectionID,
                        transition: rightSpan.transition,
                        mailbox: mailbox
                    ))
                }
            }
        }

        instructions.sort { $0.timeRange.start < $1.timeRange.start }
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = TransitionVideoCompositor.self
        videoComposition.renderSize = CGSize(
            width: max(2, abs(naturalSize.width)),
            height: max(2, abs(naturalSize.height))
        )
        if minFrameDuration.isNumeric, minFrameDuration > .zero {
            videoComposition.frameDuration = minFrameDuration
        } else if nominalFrameRate.isFinite, nominalFrameRate > 0 {
            videoComposition.frameDuration = FrameRate.matching(Double(nominalFrameRate)).frameDuration
        } else {
            videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        }
        videoComposition.instructions = instructions
        return (composition, videoComposition)
    }
}
