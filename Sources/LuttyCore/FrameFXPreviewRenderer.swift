import AVFoundation
import CoreImage
import CoreMedia
import Foundation

/// One presented, frame-FX-processed preview frame before grading, crop, scaling, or text overlays.
public struct FrameFXPreviewFrame: Sendable {
    public let image: CIImage        // presented + frame-FX processed, BEFORE grading/crop/scale/text
    public let editedTime: CMTime
    public let sourceTime: CMTime?
    public let isGap: Bool
    public let pictureOwner: UUID?
    public let temporalApplied: Bool // caller must skip spatial denoise when grading this frame

    public init(
        image: CIImage,
        editedTime: CMTime,
        sourceTime: CMTime?,
        isGap: Bool,
        pictureOwner: UUID?,
        temporalApplied: Bool
    ) {
        self.image = image
        self.editedTime = editedTime
        self.sourceTime = sourceTime
        self.isGap = isGap
        self.pictureOwner = pictureOwner
        self.temporalApplied = temporalApplied
    }
}

/// Result metadata returned by `FrameFXPreviewRenderer.renderLoopToVideo`.
public struct FrameFXVideoPreviewResult: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let frames: Int
    public let duration: Double
    public let framesPerSecond: Double
    public let temporalDenoiseApplied: Bool
    public let superResolutionApplied: Bool
}

/// Renders single paused frames and bounded 2-second loops with VideoToolbox frame FX
/// (temporal denoise, optical-flow synthesis, motion blur) applied to presented source frames.
///
/// Each instance owns one stateful `VTFrameProcessorPipeline` and is **not** thread-safe:
/// create one renderer per preview job and await its calls serially.
public final class FrameFXPreviewRenderer {
    private static let maxLoopFrames = 600

    private let pipeline = VTFrameProcessorPipeline()

    public init() {}

    /// Single paused frame with temporal denoise + motion blur applied (no rate synthesis).
    public func renderPausedFrame(
        source: URL,
        grade: Grade,
        atEditedTime time: CMTime,
        quality: FrameProcessingQuality = .balanced,
        engine: GradeEngine
    ) async throws -> FrameFXPreviewFrame {
        guard GradeEngine.isVideo(source), TimelineTimeMath.isTimelineTime(time) else {
            throw LuttyError.message("Select a video frame.")
        }
        try Task.checkCancellation()

        let timeline = try await VideoFrameTimeline.load(from: source)
        let segments: [TimelineSegment] = grade.timeline.hasRetimeEdits
            ? try await timeline.retimedSegments(for: grade.timeline)
            : try await timeline.snappedSegments(for: grade.timeline)

        let resolved = try await resolvePausedFrame(
            timeline: timeline,
            segments: segments,
            grade: grade,
            atEditedTime: time
        )
        try Task.checkCancellation()

        if resolved.isGap {
            return FrameFXPreviewFrame(
                image: resolved.image,
                editedTime: resolved.editedTime,
                sourceTime: nil,
                isGap: true,
                pictureOwner: nil,
                temporalApplied: false
            )
        }

        let sourceIsHDR = ViewerSurface.isHighDynamicRange(
            sourceIsTaggedHDR: timeline.hasHDRTransfer,
            input: grade.input
        )
        let needsDenoise = !sourceIsHDR
            && grade.picture.temporalNoiseReduction
            && PictureAdjustments.clamp(grade.picture.noiseReduction, to: 0...1) > 0
        let needsBlur = PictureAdjustments.clamp(grade.picture.motionBlur, to: 0...1) > 0

        var prevNeighbor: (image: CIImage, time: CMTime)?
        var nextNeighbor: (image: CIImage, time: CMTime)?
        if (needsDenoise || needsBlur), let currentSourceTime = resolved.sourceTime {
            var cache: [SampleTimeKey: (image: CIImage, time: CMTime)] = [:]
            let bounds = neighborSourceBounds(for: resolved.segment, timelineDuration: timeline.durationTime)
            if let bounds {
                prevNeighbor = try await decodeSameSegmentNeighbor(
                    from: currentSourceTime,
                    step: -1,
                    bounds: bounds,
                    timeline: timeline,
                    input: grade.input,
                    cache: &cache
                )
                nextNeighbor = try await decodeSameSegmentNeighbor(
                    from: currentSourceTime,
                    step: 1,
                    bounds: bounds,
                    timeline: timeline,
                    input: grade.input,
                    cache: &cache
                )
            }
        }

        let fxTime = resolved.sourceTime ?? time
        // Single paused frame is random-access: reset stateful VT history so repeated paused seeks
        // on the same renderer never bleed temporal state across unrelated frames.
        let denoised = pipeline.denoiseIfNeeded(
            current: resolved.image,
            currentTime: fxTime,
            previous: prevNeighbor,
            next: nextNeighbor,
            picture: grade.picture,
            isDiscontinuity: true,
            sourceIsHDR: sourceIsHDR,
            context: engine.context
        )
        let finalImage = pipeline.blurIfNeeded(
            current: denoised.image,
            currentTime: fxTime,
            previous: prevNeighbor,
            next: nextNeighbor,
            picture: grade.picture,
            isDiscontinuity: true,
            quality: quality,
            context: engine.context
        )

        return FrameFXPreviewFrame(
            image: finalImage,
            editedTime: resolved.editedTime,
            sourceTime: resolved.sourceTime,
            isGap: false,
            pictureOwner: resolved.pictureOwner,
            temporalApplied: denoised.applied
        )
    }

    /// Bounded loop of FX frames on an output grid around `center` ([center-0.5s, center+1.5s]
    /// clamped to the edited duration), step = frameRate.frameDuration. Optical-flow synthesis
    /// between bracketing source frames only when frameRateMode == .opticalFlow and the tick
    /// falls strictly between source samples of one continuous segment (never across cuts/gaps).
    public func renderLoop(
        source: URL,
        grade: Grade,
        center: CMTime,
        duration: Double = 2.0,
        frameRate: FrameRate,
        frameRateMode: FrameRateConversionMode = .cadence,
        quality: FrameProcessingQuality = .balanced,
        engine: GradeEngine,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> [FrameFXPreviewFrame] {
        guard GradeEngine.isVideo(source) else {
            throw LuttyError.message("Select a video frame.")
        }
        guard TimelineTimeMath.isTimelineTime(center) else {
            throw LuttyError.message("Video time must be finite.")
        }
        guard duration.isFinite, duration > 0 else {
            throw LuttyError.message("Preview duration must be positive.")
        }
        try Task.checkCancellation()

        let timeline = try await VideoFrameTimeline.load(from: source)
        let segments: [TimelineSegment] = grade.timeline.hasRetimeEdits
            ? try await timeline.retimedSegments(for: grade.timeline)
            : try await timeline.snappedSegments(for: grade.timeline)
        guard !segments.isEmpty else {
            throw LuttyError.message("The video has no playable frame.")
        }

        let editedDuration = segments.last?.endTime ?? timeline.durationTime
        guard editedDuration.isNumeric, editedDuration > .zero else {
            throw LuttyError.message("The video has no playable frame.")
        }

        let ticks = Self.loopTicks(
            center: center,
            duration: duration,
            editedDuration: editedDuration,
            step: frameRate.frameDuration,
            maxFrames: Self.maxLoopFrames
        )
        guard !ticks.isEmpty else { return [] }

        let sourceIsHDR = ViewerSurface.isHighDynamicRange(
            sourceIsTaggedHDR: timeline.hasHDRTransfer,
            input: grade.input
        )
        let needsDenoise = !sourceIsHDR
            && grade.picture.temporalNoiseReduction
            && PictureAdjustments.clamp(grade.picture.noiseReduction, to: 0...1) > 0
        let needsBlur = PictureAdjustments.clamp(grade.picture.motionBlur, to: 0...1) > 0

        var cache: [SampleTimeKey: (image: CIImage, time: CMTime)] = [:]
        var fallbackExtent: CGRect?
        var previousSegmentID: UUID?
        var previousWasGap = false
        var frames: [FrameFXPreviewFrame] = []
        frames.reserveCapacity(ticks.count)

        for (tickIndex, tick) in ticks.enumerated() {
            try Task.checkCancellation()

            let segmentIndex = segments.firstIndex { $0.startTime <= tick && tick < $0.endTime }
                ?? (segments.count - 1)
            let segment = segments[segmentIndex]

            if segment.isGap {
                let extent: CGRect
                if let known = fallbackExtent {
                    extent = known
                } else {
                    let first = try await timeline.frame(at: 0, input: grade.input)
                    fallbackExtent = first.image.extent
                    extent = first.image.extent
                }
                let black = CIImage(color: .black).cropped(to: extent)
                frames.append(FrameFXPreviewFrame(
                    image: black,
                    editedTime: tick,
                    sourceTime: nil,
                    isGap: true,
                    pictureOwner: nil,
                    temporalApplied: false
                ))
                previousSegmentID = segment.id
                previousWasGap = true
                progress?(Double(tickIndex + 1) / Double(ticks.count))
                continue
            }

            let isDiscontinuity = (tickIndex == 0) || (previousSegmentID != segment.id) || previousWasGap

            // Freeze segments have constant sourceTime(at:) and zero source span (sourceStartTime == sourceEndTime),
            // so validNextTime is nil, phase collapses to 0, and the held sample repeats with no special-casing.
            let requested = segment.sourceTime(at: tick)
            let currentSampleTime = try await resolvedSampleTime(
                for: requested,
                in: segment,
                segmentIndex: segmentIndex,
                segments: segments,
                timeline: timeline
            )
            let currentDecoded = try await decodeCached(
                at: currentSampleTime,
                timeline: timeline,
                input: grade.input,
                cache: &cache
            )
            if fallbackExtent == nil {
                fallbackExtent = currentDecoded.image.extent
            }

            let validNextTime: CMTime?
            if segment.sourceEndTime > segment.sourceStartTime,
               let steppedNext = try? await timeline.steppedTimestamp(from: currentDecoded.time, by: 1),
               steppedNext > currentDecoded.time,
               steppedNext < segment.sourceEndTime {
                validNextTime = steppedNext
            } else {
                validNextTime = nil
            }

            let phase: Double
            if let nextTime = validNextTime {
                let span = (nextTime - currentDecoded.time).seconds
                if span > 0 {
                    let raw = (requested - currentDecoded.time).seconds / span
                    phase = raw.isFinite ? min(1.0, max(0.0, raw)) : 0.0
                } else {
                    phase = 0.0
                }
            } else {
                phase = 0.0
            }

            var prevNeighbor: (image: CIImage, time: CMTime)?
            var nextNeighbor: (image: CIImage, time: CMTime)?
            if needsDenoise || needsBlur,
               let bounds = neighborSourceBounds(for: segment, timelineDuration: timeline.durationTime) {
                prevNeighbor = try await decodeSameSegmentNeighbor(
                    from: currentDecoded.time,
                    step: -1,
                    bounds: bounds,
                    timeline: timeline,
                    input: grade.input,
                    cache: &cache
                )
                nextNeighbor = try await decodeSameSegmentNeighbor(
                    from: currentDecoded.time,
                    step: 1,
                    bounds: bounds,
                    timeline: timeline,
                    input: grade.input,
                    cache: &cache
                )
            }

            // Pipeline order matches export append(): denoise current sample -> synthesize -> motion blur.
            let denoised = pipeline.denoiseIfNeeded(
                current: currentDecoded.image,
                currentTime: currentDecoded.time,
                previous: prevNeighbor,
                next: nextNeighbor,
                picture: grade.picture,
                isDiscontinuity: isDiscontinuity,
                sourceIsHDR: sourceIsHDR,
                context: engine.context
            )

            let instantaneousRate = segment.instantaneousRate(at: tick)
            let slowMoMethod = SlowMotionSynthesizer.effectiveMethod(
                for: segment,
                instantaneousRate: instantaneousRate
            )

            let synthesized: CIImage
            let resolvedSourceTime: CMTime
            if let nextTime = validNextTime, phase > 1e-4, phase < 1.0 - 1e-4, slowMoMethod != .nearest {
                let nextDecoded = try await decodeCached(
                    at: nextTime,
                    timeline: timeline,
                    input: grade.input,
                    cache: &cache
                )
                if slowMoMethod == .opticalFlow || slowMoMethod == .automatic,
                   let interpolated = pipeline.interpolate(
                       previous: denoised.image,
                       previousTime: currentDecoded.time,
                       next: nextDecoded.image,
                       nextTime: nextDecoded.time,
                       phase: phase,
                       isDiscontinuity: isDiscontinuity,
                       quality: quality,
                       context: engine.context
                   ) {
                    synthesized = interpolated
                } else {
                    synthesized = SlowMotionSynthesizer.blendLinear(
                        previous: denoised.image,
                        next: nextDecoded.image,
                        phase: phase
                    )
                }
                resolvedSourceTime = requested
            } else if frameRateMode == .opticalFlow,
                      let nextTime = validNextTime, phase > 1e-4, phase < 1.0 - 1e-4 {
                let nextDecoded = try await decodeCached(
                    at: nextTime,
                    timeline: timeline,
                    input: grade.input,
                    cache: &cache
                )
                if let interpolated = pipeline.interpolate(
                    previous: denoised.image,
                    previousTime: currentDecoded.time,
                    next: nextDecoded.image,
                    nextTime: nextDecoded.time,
                    phase: phase,
                    isDiscontinuity: isDiscontinuity,
                    quality: quality,
                    context: engine.context
                ) {
                    synthesized = interpolated
                } else {
                    synthesized = SlowMotionSynthesizer.blendLinear(
                        previous: denoised.image,
                        next: nextDecoded.image,
                        phase: phase
                    )
                }
                resolvedSourceTime = requested
            } else {
                synthesized = denoised.image
                resolvedSourceTime = currentDecoded.time
            }

            let finalImage = pipeline.blurIfNeeded(
                current: synthesized,
                currentTime: resolvedSourceTime,
                previous: prevNeighbor,
                next: nextNeighbor,
                picture: grade.picture,
                isDiscontinuity: isDiscontinuity,
                quality: quality,
                context: engine.context
            )

            frames.append(FrameFXPreviewFrame(
                image: finalImage,
                editedTime: tick,
                sourceTime: resolvedSourceTime,
                isGap: false,
                pictureOwner: segment.sectionID,
                temporalApplied: denoised.applied
            ))
            previousSegmentID = segment.id
            previousWasGap = false
            progress?(Double(tickIndex + 1) / Double(ticks.count))
        }

        return frames
    }

    /// Renders a bounded preview loop around `center` using `renderLoop(...)` and encodes it to an MP4/MOV
    /// through the shared `ProductionExport.render` graph (including optional post-grade Super Resolution).
    public func renderLoopToVideo(
        source: URL,
        grade: Grade,
        plan: ProductionExport.Plan,
        center: CMTime,
        duration: Double = 2.0,
        frameRate: FrameRate,
        frameRateMode: FrameRateConversionMode = .cadence,
        enhanceResolution: Bool = false,
        quality: FrameProcessingQuality = .balanced,
        destination: URL,
        engine: GradeEngine,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> FrameFXVideoPreviewResult {
        let replacementSession = try await PictureReplacementRenderer.openForExport(of: grade, clipURL: source)
        defer { replacementSession?.close() }

        let loopProgress: (@Sendable (Double) -> Void)? = progress.map { cb in
            { @Sendable fraction in cb(fraction * 0.65) }
        }
        let frames = try await renderLoop(
            source: source,
            grade: grade,
            center: center,
            duration: duration,
            frameRate: frameRate,
            frameRateMode: frameRateMode,
            quality: quality,
            engine: engine,
            progress: loopProgress
        )
        guard !frames.isEmpty else {
            throw LuttyError.message("The video preview produced no frames.")
        }

        let fileType: AVFileType = destination.pathExtension.lowercased() == "mov" ? .mov : .mp4
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        let width = max(2, plan.width - (plan.width % 2))
        let height = max(2, plan.height - (plan.height % 2))
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: max(2_000_000, plan.videoBitrate ?? 8_000_000),
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttributes
        )
        guard writer.canAdd(input) else {
            throw LuttyError.message("Could not configure video preview writer.")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start writing preview video.")
        }
        writer.startSession(atSourceTime: .zero)

        let upscaling = plan.width > Int(plan.crop.width.rounded()) || plan.height > Int(plan.crop.height.rounded())
        let trySuperResolution = enhanceResolution && upscaling
        var srApplied = false
        var temporalAppliedAny = false
        let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? GradeEngine.sRGB
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)

        for (index, frame) in frames.enumerated() {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            if frame.temporalApplied { temporalAppliedAny = true }

            let srTime = frame.sourceTime ?? frame.editedTime
            let enhanceClosure: ((CIImage) -> CIImage)? = (trySuperResolution && !frame.isGap) ? { graded in
                if let upscaled = self.pipeline.superResolve(
                    graded,
                    time: srTime,
                    isDiscontinuity: index == 0,
                    context: engine.context
                ) {
                    srApplied = true
                    return upscaled
                }
                return graded
            } : nil

            var renderGrade = frame.isGap ? Grade() : grade
            renderGrade.pictureReplacementSession = frame.isGap ? nil : replacementSession
            renderGrade.textOverlays = grade.textOverlays
            renderGrade.textTokenContext = grade.textTokenContext
            let rendered = ProductionExport.render(
                frame.image,
                plan: plan,
                grade: renderGrade,
                engine: engine,
                opaque: true,
                time: frame.editedTime.seconds,
                pictureUnavailable: frame.isGap,
                size: CGSize(width: width, height: height),
                pictureOwner: frame.isGap ? nil : frame.pictureOwner,
                sourceTime: frame.isGap ? nil : frame.sourceTime,
                sourceIsHDR: false,
                skipSpatialNoiseReduction: frame.temporalApplied,
                enhanceGraded: enhanceClosure
            )
            try replacementSession?.checkFailure()

            var pixelBuffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            } else {
                CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    pixelAttributes as CFDictionary,
                    &pixelBuffer
                )
            }
            guard let buffer = pixelBuffer else {
                throw LuttyError.message("Could not allocate a preview video frame.")
            }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            engine.context.render(rendered, to: buffer, bounds: bounds, colorSpace: rec709)

            let pts = CMTimeMultiply(frameRate.frameDuration, multiplier: Int32(index))
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw writer.error ?? LuttyError.message("Could not append preview video frame.")
            }
            progress?(0.65 + 0.35 * Double(index + 1) / Double(frames.count))
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Could not finalize preview video.")
        }

        let actualDuration = Double(frames.count) / max(1.0, frameRate.value)
        return FrameFXVideoPreviewResult(
            width: width,
            height: height,
            frames: frames.count,
            duration: actualDuration,
            framesPerSecond: frameRate.value,
            temporalDenoiseApplied: temporalAppliedAny,
            superResolutionApplied: srApplied
        )
    }

    // MARK: - Private Helpers

    private struct ResolvedPausedFrame {
        let image: CIImage
        let editedTime: CMTime
        let sourceTime: CMTime?
        let isGap: Bool
        let pictureOwner: UUID?
        let segment: TimelineSegment?
    }

    /// Mirrors `GradeEngine.editedVideoFrameWithHDR` on the already-loaded `VideoFrameTimeline`
    /// so `renderPausedFrame` loads the timeline only once and preserves exact rational `CMTime`.
    private func resolvePausedFrame(
        timeline: VideoFrameTimeline,
        segments: [TimelineSegment],
        grade: Grade,
        atEditedTime time: CMTime
    ) async throws -> ResolvedPausedFrame {
        if grade.timeline.hasRetimeEdits {
            guard let end = segments.last?.endTime else {
                throw LuttyError.message("The video has no retimed frame at this time.")
            }
            let clamped = min(max(.zero, time), end)
            let tick = await timeline.retimedTime(
                from: clamped,
                by: 0,
                end: end,
                frameDuration: grade.timeline.conformedFrameRate?.frameDuration
            ) ?? clamped
            let frame = try await timeline.retimedFrameWithOwner(
                at: time,
                segments: segments,
                input: grade.input,
                conformedFrameRate: grade.timeline.conformedFrameRate
            )
            return ResolvedPausedFrame(
                image: frame.image,
                editedTime: tick,
                sourceTime: frame.sourceTime,
                isGap: frame.isGap,
                pictureOwner: frame.pictureOwner,
                segment: TimelineSegment.containing(tick, in: segments)
            )
        }

        if !grade.timeline.changesPlayback {
            let cursor = min(max(.zero, time), timeline.durationTime)
            let frame = try await timeline.frameWithTimestamp(at: cursor, input: grade.input)
            let owner = ShotFrameOwner.sectionID(at: frame.time, in: segments, mode: .point)
            return ResolvedPausedFrame(
                image: frame.image,
                editedTime: cursor,
                sourceTime: frame.time,
                isGap: false,
                pictureOwner: owner,
                segment: TimelineSegment.containing(cursor, in: segments)
            )
        }

        guard let end = segments.last?.endTime else {
            throw LuttyError.message("The video has no playable frame.")
        }
        let cursor = min(max(.zero, time), end)
        let index = segments.firstIndex { $0.startTime <= cursor && cursor < $0.endTime } ?? (segments.count - 1)
        let segment = segments[index]
        if segment.isGap {
            let first = try await timeline.frame(at: 0, input: grade.input)
            let black = CIImage(color: .black).cropped(to: first.image.extent)
            return ResolvedPausedFrame(
                image: black,
                editedTime: cursor,
                sourceTime: nil,
                isGap: true,
                pictureOwner: nil,
                segment: segment
            )
        }

        let requestedTime: CMTime
        if cursor == segment.startTime {
            requestedTime = segment.sourceStartTime
        } else if cursor == segment.endTime {
            requestedTime = segment.sourceEndTime
        } else {
            requestedTime = segment.sourceTime(at: cursor)
        }
        let sourceTime = try await resolvedSampleTime(
            for: requestedTime,
            in: segment,
            segmentIndex: index,
            segments: segments,
            timeline: timeline
        )
        let frame = try await timeline.frameWithTimestamp(at: sourceTime, input: grade.input)
        let owner: UUID
        if frame.time < segment.sourceStartTime, index > 0, !segments[index - 1].isGap,
           segments[index - 1].sourceEndTime == segment.sourceStartTime {
            owner = segments[index - 1].sectionID
        } else {
            owner = segment.sectionID
        }
        return ResolvedPausedFrame(
            image: frame.image,
            editedTime: cursor,
            sourceTime: frame.time,
            isGap: false,
            pictureOwner: owner,
            segment: segment
        )
    }

    private func resolvedSampleTime(
        for requested: CMTime,
        in segment: TimelineSegment,
        segmentIndex: Int,
        segments: [TimelineSegment],
        timeline: VideoFrameTimeline
    ) async throws -> CMTime {
        let displayedTime = try await timeline.steppedTimestamp(from: requested, by: 0)
        guard segment.sourceEndTime > segment.sourceStartTime else {
            return displayedTime
        }
        if displayedTime >= segment.sourceEndTime {
            return try await timeline.steppedTimestamp(from: displayedTime, by: -1)
        }
        if displayedTime < segment.sourceStartTime,
           segmentIndex == 0 || segments[segmentIndex - 1].isGap
           || segments[segmentIndex - 1].sourceEndTime != segment.sourceStartTime {
            return try await timeline.steppedTimestamp(from: displayedTime, by: 1)
        }
        return displayedTime
    }

    private func neighborSourceBounds(
        for segment: TimelineSegment?,
        timelineDuration: CMTime
    ) -> (start: CMTime, end: CMTime)? {
        guard let segment else {
            return (.zero, timelineDuration)
        }
        guard !segment.isGap, !segment.isFreeze, segment.sourceEndTime > segment.sourceStartTime else {
            return nil
        }
        return (segment.sourceStartTime, segment.sourceEndTime)
    }

    private func decodeSameSegmentNeighbor(
        from currentTime: CMTime,
        step: Int,
        bounds: (start: CMTime, end: CMTime),
        timeline: VideoFrameTimeline,
        input: InputProfile,
        cache: inout [SampleTimeKey: (image: CIImage, time: CMTime)]
    ) async throws -> (image: CIImage, time: CMTime)? {
        guard let stepped = try? await timeline.steppedTimestamp(from: currentTime, by: step),
              stepped != currentTime,
              stepped >= bounds.start,
              stepped < bounds.end else {
            return nil
        }
        let decoded = try await decodeCached(at: stepped, timeline: timeline, input: input, cache: &cache)
        guard decoded.time != currentTime,
              decoded.time >= bounds.start,
              decoded.time < bounds.end else {
            return nil
        }
        return decoded
    }

    private func decodeCached(
        at time: CMTime,
        timeline: VideoFrameTimeline,
        input: InputProfile,
        cache: inout [SampleTimeKey: (image: CIImage, time: CMTime)]
    ) async throws -> (image: CIImage, time: CMTime) {
        let requestKey = SampleTimeKey(time)
        if let cached = cache[requestKey] {
            return cached
        }
        let decoded = try await timeline.frameWithTimestamp(at: time, input: input)
        cache[requestKey] = decoded
        cache[SampleTimeKey(decoded.time)] = decoded
        return decoded
    }

    /// Computes `[start, end)` output ticks: `start = clamp(center - duration * 0.25, 0, max(0, editedDuration - duration))`,
    /// stepping by exact rational multiples of `step` while `< min(start + duration, editedDuration)` (capped at `maxFrames`).
    private static func loopTicks(
        center: CMTime,
        duration: Double,
        editedDuration: CMTime,
        step: CMTime,
        maxFrames: Int
    ) -> [CMTime] {
        guard step.isNumeric, step > .zero, maxFrames > 0 else { return [] }
        let editedSeconds = editedDuration.seconds
        guard editedSeconds.isFinite, editedSeconds > 0 else { return [] }

        let startSeconds = min(
            max(0.0, center.seconds - duration * 0.25),
            max(0.0, editedSeconds - duration)
        )
        let preferredScale = max(step.timescale, 600)
        let windowStart: CMTime = startSeconds <= 0.0
            ? .zero
            : CMTime(seconds: startSeconds, preferredTimescale: preferredScale)
        let windowEnd: CMTime
        if startSeconds + duration >= editedSeconds {
            windowEnd = editedDuration
        } else {
            windowEnd = min(
                editedDuration,
                windowStart + CMTime(seconds: duration, preferredTimescale: preferredScale)
            )
        }
        guard windowStart < windowEnd else { return [] }

        var ticks: [CMTime] = []
        var index: Int64 = 0
        while ticks.count < maxFrames {
            let offset = CMTime(value: step.value * index, timescale: step.timescale)
            let tick = windowStart + offset
            guard tick.isNumeric, tick < windowEnd else { break }
            ticks.append(tick)
            index += 1
        }
        return ticks
    }

    private struct SampleTimeKey: Hashable {
        let numerator: Int64
        let denominator: Int64

        init(_ time: CMTime) {
            if time.isNumeric, time.timescale > 0 {
                let num = Int64(time.value)
                let den = Int64(time.timescale)
                let g = Self.gcd(num == Int64.min ? num : abs(num), den)
                self.numerator = num / g
                self.denominator = den / g
            } else {
                self.numerator = Int64(time.value)
                self.denominator = Int64(time.timescale)
            }
        }

        private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
            var x = a
            var y = b
            while y != 0 {
                let r = x % y
                x = y
                y = r
            }
            return max(1, x)
        }
    }
}
