import CoreImage
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import os
import VideoToolbox

/// Opaque handle to a computed bidirectional flow (`VTFrameProcessorOpticalFlow` inside),
/// so macOS 14 callers never name the 15.4-only type.
final class VTPrecomputedFlow {
    fileprivate let storage: AnyObject // VTFrameProcessorOpticalFlow when available

    fileprivate init(storage: AnyObject) {
        self.storage = storage
    }
}

/// Serial, caller-owned `VTFrameProcessor` sessions for export/preview frame FX.
/// Not thread-safe: one instance per render job, used from one queue (like `OpticalFlowSession`).
/// Every method returns `nil` on unsupported OS/hardware/geometry/timeout so callers fall back
/// (`blendLinear` for interpolation, source frame for blur).
final class VTFrameProcessorPipeline {
    typealias Stats = FrameProcessingCalibrationStore.StageStats

    // Shared timeout/detachment pattern with `OpticalFlowSession.ProcessCompletionBox` pending a future dedup.
    @available(macOS 15.4, *)
    private final class ProcessCompletionBox: @unchecked Sendable {
        private struct State: Sendable {
            var finished = false
            var timedOut = false
            var error: (any Error)?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let processor: VTFrameProcessor
        private let retainedOutputs: [AnyObject]

        init(processor: VTFrameProcessor, retainedOutputs: [AnyObject]) {
            self.processor = processor
            self.retainedOutputs = retainedOutputs
        }

        func complete(error: (any Error)?) {
            let shouldEndRetiredSession = state.withLock { current -> Bool in
                current.finished = true
                current.error = error
                return current.timedOut
            }
            if shouldEndRetiredSession {
                DispatchQueue.global(qos: .utility).async { [self] in
                    self.processor.endSession()
                }
            }
            withExtendedLifetime(retainedOutputs) {}
        }

        func finalizeWait(didTimeOut: Bool) -> (finished: Bool, timedOut: Bool, error: (any Error)?) {
            state.withLock { current in
                if !current.finished && didTimeOut {
                    current.timedOut = true
                }
                return (current.finished, current.timedOut, current.error)
            }
        }
    }

    private struct FlowSessionKey: Equatable {
        let width: Int
        let height: Int
        let quality: FrameProcessingQuality
    }

    private struct FRCSessionKey: Equatable {
        let width: Int
        let height: Int
        let quality: FrameProcessingQuality
        let usePrecomputedFlow: Bool
    }

    private struct MotionBlurSessionKey: Equatable {
        let width: Int
        let height: Int
        let quality: FrameProcessingQuality
        let usePrecomputedFlow: Bool
    }

    private struct TemporalDenoiseSessionKey: Equatable {
        let width: Int
        let height: Int
        let sourcePixelFormat: OSType
    }

    private struct SuperResolutionSessionKey: Equatable {
        let width: Int
        let height: Int
        let scaleFactor: Int
    }

    private struct SessionSlot<Key: Equatable> {
        var key: Key?
        var processorStorage: AnyObject?
        var configurationStorage: AnyObject?
        var lastPair: (CMTime, CMTime)?
        var hasSubmitted = false

        mutating func end() {
            if #available(macOS 15.4, *) {
                if let processor = processorStorage as? VTFrameProcessor {
                    processor.endSession()
                }
            }
            detachTainted()
        }

        mutating func detachTainted() {
            processorStorage = nil
            configurationStorage = nil
            key = nil
            lastPair = nil
            hasSubmitted = false
        }

        mutating func resetSubmissionHistory() {
            lastPair = nil
            hasSubmitted = false
        }
    }

    private struct CachedFlowKey: Equatable {
        let previousTime: CMTime
        let nextTime: CMTime
        let width: Int
        let height: Int
        let quality: FrameProcessingQuality
    }

    private var flowSlot = SessionSlot<FlowSessionKey>()
    private var frcSlot = SessionSlot<FRCSessionKey>()
    private var blurSlot = SessionSlot<MotionBlurSessionKey>()
    private var temporalDenoiseSlot = SessionSlot<TemporalDenoiseSessionKey>()
    private var superResolutionSlot = SessionSlot<SuperResolutionSessionKey>()
    private var cachedFlowEntry: (key: CachedFlowKey, flow: VTPrecomputedFlow)?
    private var superResolutionPreviousInputFrameStorage: AnyObject?  // VTFrameProcessorFrame when available
    private var superResolutionPreviousOutputFrameStorage: AnyObject? // VTFrameProcessorFrame when available
    private var pixelTransferSession: VTPixelTransferSession?
    private(set) var observedStats: [String: Stats] = [:]

    init() {}

    deinit {
        endAllSessions()
    }

    func endAllSessions() {
        flowSlot.end()
        frcSlot.end()
        blurSlot.end()
        temporalDenoiseSlot.end()
        superResolutionSlot.end()
        cachedFlowEntry = nil
        clearSuperResolutionHistory()
        if let pixelTransferSession {
            VTPixelTransferSessionInvalidate(pixelTransferSession)
            self.pixelTransferSession = nil
        }
    }

    private func clearSuperResolutionHistory() {
        superResolutionPreviousInputFrameStorage = nil
        superResolutionPreviousOutputFrameStorage = nil
    }

    func opticalFlow(
        previous: CIImage,
        previousTime: CMTime,
        next: CIImage,
        nextTime: CMTime,
        isDiscontinuity: Bool,
        quality: FrameProcessingQuality,
        context: CIContext
    ) -> VTPrecomputedFlow? {
        guard #available(macOS 15.4, *),
              VTOpticalFlowConfiguration.isSupported else {
            return nil
        }

        guard let (targetRect, width, height) = validatedIntegralExtent(previous),
              let (nextRect, nextWidth, nextHeight) = validatedIntegralExtent(next),
              nextWidth == width, nextHeight == height else {
            return nil
        }

        guard let (processor, configuration) = ensureFlowSession(width: width, height: height, quality: quality) else {
            return nil
        }

        guard let pixelFormat = preferredPixelFormat(from: configuration.supportedPixelFormats) else {
            return nil
        }

        let originBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let prevAtOrigin = previous.transformed(by: CGAffineTransform(translationX: -targetRect.minX, y: -targetRect.minY))
        let nextAtOrigin = next.transformed(by: CGAffineTransform(translationX: -nextRect.minX, y: -nextRect.minY))

        guard let prevPrepared = renderInputBuffer(
            prevAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            attributes: configuration.sourcePixelBufferAttributes,
            context: context
        ),
        let nextPrepared = renderInputBuffer(
            nextAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            attributes: configuration.sourcePixelBufferAttributes,
            context: context
        ) else {
            return nil
        }

        let flowDestAttrs = configuration.destinationPixelBufferAttributes
        let flowSpec = flowBufferSpec(
            from: flowDestAttrs,
            fallbackWidth: width,
            fallbackHeight: height,
            fallbackFormat: configuration.supportedPixelFormats.first ?? pixelFormat
        )
        guard let forwardBuffer = allocatePixelBuffer(
            width: flowSpec.width,
            height: flowSpec.height,
            pixelFormat: flowSpec.pixelFormat,
            requiredAttributes: flowDestAttrs
        ),
        let backwardBuffer = allocatePixelBuffer(
            width: flowSpec.width,
            height: flowSpec.height,
            pixelFormat: flowSpec.pixelFormat,
            requiredAttributes: flowDestAttrs
        ) else {
            return nil
        }

        guard let prevFrame = VTFrameProcessorFrame(buffer: prevPrepared, presentationTimeStamp: previousTime),
              let nextFrame = VTFrameProcessorFrame(buffer: nextPrepared, presentationTimeStamp: nextTime),
              let opticalFlow = VTFrameProcessorOpticalFlow(forwardFlow: forwardBuffer, backwardFlow: backwardBuffer) else {
            return nil
        }

        let submissionMode: VTOpticalFlowParameters.SubmissionMode =
            (isDiscontinuity || !flowSlot.hasSubmitted) ? .random : .sequential

        guard let parameters = VTOpticalFlowParameters(
            sourceFrame: prevFrame,
            nextFrame: nextFrame,
            submissionMode: submissionMode,
            destinationOpticalFlow: opticalFlow
        ) else {
            return nil
        }

        guard runProcess(
            processor: processor,
            parameters: parameters,
            retainedOutputs: [forwardBuffer, backwardBuffer, opticalFlow],
            slot: &flowSlot,
            processorName: "opticalFlow",
            megapixels: (Double(width) * Double(height)) / 1_000_000.0
        ) else {
            return nil
        }

        flowSlot.hasSubmitted = true
        flowSlot.lastPair = (previousTime, nextTime)
        return VTPrecomputedFlow(storage: opticalFlow)
    }

    func interpolate(
        previous: CIImage,
        previousTime: CMTime,
        next: CIImage,
        nextTime: CMTime,
        phase: Double,
        isDiscontinuity: Bool,
        quality: FrameProcessingQuality,
        precomputedFlow: VTPrecomputedFlow? = nil,
        context: CIContext
    ) -> CIImage? {
        guard #available(macOS 15.4, *),
              VTFrameRateConversionConfiguration.isSupported,
              phase.isFinite, phase > 1e-4, phase < 1.0 - 1e-4 else {
            return nil
        }

        let flowObject: VTFrameProcessorOpticalFlow?
        if let precomputedFlow {
            guard let unwrapped = precomputedFlow.storage as? VTFrameProcessorOpticalFlow else {
                return nil
            }
            flowObject = unwrapped
        } else {
            flowObject = nil
        }

        guard let (targetRect, width, height) = validatedIntegralExtent(previous),
              let (nextRect, nextWidth, nextHeight) = validatedIntegralExtent(next),
              nextWidth == width, nextHeight == height else {
            return nil
        }

        let interpSeconds = previousTime.seconds + (nextTime.seconds - previousTime.seconds) * phase
        guard interpSeconds.isFinite else {
            return nil
        }
        let destPTS = CMTime(seconds: interpSeconds, preferredTimescale: max(600, previousTime.timescale))

        guard let (processor, configuration) = ensureFRCSession(
            width: width,
            height: height,
            quality: quality,
            usePrecomputedFlow: flowObject != nil
        ) else {
            return nil
        }

        guard let pixelFormat = preferredPixelFormat(from: configuration.supportedPixelFormats) else {
            return nil
        }

        let originBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let prevAtOrigin = previous.transformed(by: CGAffineTransform(translationX: -targetRect.minX, y: -targetRect.minY))
        let nextAtOrigin = next.transformed(by: CGAffineTransform(translationX: -nextRect.minX, y: -nextRect.minY))

        guard let prevPrepared = renderInputBuffer(
            prevAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            attributes: configuration.sourcePixelBufferAttributes,
            context: context
        ),
        let nextPrepared = renderInputBuffer(
            nextAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            attributes: configuration.sourcePixelBufferAttributes,
            context: context
        ) else {
            return nil
        }

        guard let destinationBuffer = allocatePixelBuffer(
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            requiredAttributes: configuration.destinationPixelBufferAttributes
        ) else {
            return nil
        }

        guard let prevFrame = VTFrameProcessorFrame(buffer: prevPrepared, presentationTimeStamp: previousTime),
              let nextFrame = VTFrameProcessorFrame(buffer: nextPrepared, presentationTimeStamp: nextTime),
              let destFrame = VTFrameProcessorFrame(buffer: destinationBuffer, presentationTimeStamp: destPTS) else {
            return nil
        }

        let submissionMode: VTFrameRateConversionParameters.SubmissionMode
        if isDiscontinuity || frcSlot.lastPair == nil {
            submissionMode = .random
        } else if let last = frcSlot.lastPair, last.0 == previousTime && last.1 == nextTime {
            submissionMode = .sequentialReferencesUnchanged
        } else {
            submissionMode = .sequential
        }

        guard let parameters = VTFrameRateConversionParameters(
            sourceFrame: prevFrame,
            nextFrame: nextFrame,
            opticalFlow: flowObject,
            interpolationPhase: [Float(phase)],
            submissionMode: submissionMode,
            destinationFrames: [destFrame]
        ) else {
            return nil
        }

        guard runProcess(
            processor: processor,
            parameters: parameters,
            retainedOutputs: [destinationBuffer],
            slot: &frcSlot,
            processorName: "frameRateConversion",
            megapixels: (Double(width) * Double(height)) / 1_000_000.0
        ) else {
            return nil
        }

        frcSlot.hasSubmitted = true
        frcSlot.lastPair = (previousTime, nextTime)
        let output = CIImage(cvPixelBuffer: destinationBuffer, options: [.colorSpace: GradeEngine.rec709])
            .cropped(to: originBounds)
        return output.transformed(by: CGAffineTransform(translationX: targetRect.minX, y: targetRect.minY))
    }

    /// `strength` 0...1 mapped to `VTMotionBlurParameters` 1...100; returns `nil` at `strength <= 0`.
    func motionBlur(
        current: CIImage,
        currentTime: CMTime,
        previous: CIImage?,
        previousTime: CMTime?,
        next: CIImage?,
        nextTime: CMTime?,
        strength: Double,
        isDiscontinuity: Bool,
        quality: FrameProcessingQuality,
        nextFlow: VTPrecomputedFlow? = nil,
        previousFlow: VTPrecomputedFlow? = nil,
        context: CIContext
    ) -> CIImage? {
        guard #available(macOS 15.4, *),
              VTMotionBlurConfiguration.isSupported,
              strength.isFinite else {
            return nil
        }

        let clampedStrength = min(1.0, max(0.0, strength))
        guard clampedStrength > 0 else {
            return nil
        }
        let blurStrength = max(1, min(100, Int((clampedStrength * 100.0).rounded())))

        let nextFlowObject: VTFrameProcessorOpticalFlow?
        if let nextFlow {
            guard let unwrapped = nextFlow.storage as? VTFrameProcessorOpticalFlow else {
                return nil
            }
            nextFlowObject = unwrapped
        } else {
            nextFlowObject = nil
        }

        let previousFlowObject: VTFrameProcessorOpticalFlow?
        if let previousFlow {
            guard let unwrapped = previousFlow.storage as? VTFrameProcessorOpticalFlow else {
                return nil
            }
            previousFlowObject = unwrapped
        } else {
            previousFlowObject = nil
        }

        guard let (targetRect, width, height) = validatedIntegralExtent(current) else {
            return nil
        }

        let prevRect: CGRect?
        if let previous {
            guard previousTime != nil,
                  let (rect, prevWidth, prevHeight) = validatedIntegralExtent(previous),
                  prevWidth == width, prevHeight == height else {
                return nil
            }
            prevRect = rect
        } else {
            prevRect = nil
        }

        let nextRect: CGRect?
        if let next {
            guard nextTime != nil,
                  let (rect, nextWidth, nextHeight) = validatedIntegralExtent(next),
                  nextWidth == width, nextHeight == height else {
                return nil
            }
            nextRect = rect
        } else {
            nextRect = nil
        }

        let usePrecomputedFlow = (nextFlowObject != nil || previousFlowObject != nil)
        guard let (processor, configuration) = ensureBlurSession(
            width: width,
            height: height,
            quality: quality,
            usePrecomputedFlow: usePrecomputedFlow
        ) else {
            return nil
        }

        guard let pixelFormat = preferredPixelFormat(from: configuration.supportedPixelFormats) else {
            return nil
        }

        let originBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let sourceAttrs = configuration.sourcePixelBufferAttributes

        let currentAtOrigin = current.transformed(by: CGAffineTransform(translationX: -targetRect.minX, y: -targetRect.minY))
        guard let currentPrepared = renderInputBuffer(
            currentAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            attributes: sourceAttrs,
            context: context
        ),
        let currentFrame = VTFrameProcessorFrame(buffer: currentPrepared, presentationTimeStamp: currentTime) else {
            return nil
        }

        var prevFrame: VTFrameProcessorFrame?
        if let previous, let previousTime, let prevRect {
            let prevAtOrigin = previous.transformed(by: CGAffineTransform(translationX: -prevRect.minX, y: -prevRect.minY))
            guard let prevPrepared = renderInputBuffer(
                prevAtOrigin,
                bounds: originBounds,
                width: width,
                height: height,
                pixelFormat: pixelFormat,
                attributes: sourceAttrs,
                context: context
            ),
            let wrapped = VTFrameProcessorFrame(buffer: prevPrepared, presentationTimeStamp: previousTime) else {
                return nil
            }
            prevFrame = wrapped
        }

        var nextFrame: VTFrameProcessorFrame?
        if let next, let nextTime, let nextRect {
            let nextAtOrigin = next.transformed(by: CGAffineTransform(translationX: -nextRect.minX, y: -nextRect.minY))
            guard let nextPrepared = renderInputBuffer(
                nextAtOrigin,
                bounds: originBounds,
                width: width,
                height: height,
                pixelFormat: pixelFormat,
                attributes: sourceAttrs,
                context: context
            ),
            let wrapped = VTFrameProcessorFrame(buffer: nextPrepared, presentationTimeStamp: nextTime) else {
                return nil
            }
            nextFrame = wrapped
        }

        guard let destinationBuffer = allocatePixelBuffer(
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            requiredAttributes: configuration.destinationPixelBufferAttributes
        ),
        let destFrame = VTFrameProcessorFrame(buffer: destinationBuffer, presentationTimeStamp: currentTime) else {
            return nil
        }

        let submissionMode: VTMotionBlurParameters.SubmissionMode =
            (isDiscontinuity || !blurSlot.hasSubmitted) ? .random : .sequential

        guard let parameters = VTMotionBlurParameters(
            sourceFrame: currentFrame,
            nextFrame: nextFrame,
            previousFrame: prevFrame,
            nextOpticalFlow: nextFlowObject,
            previousOpticalFlow: previousFlowObject,
            motionBlurStrength: blurStrength,
            submissionMode: submissionMode,
            destinationFrame: destFrame
        ) else {
            return nil
        }

        guard runProcess(
            processor: processor,
            parameters: parameters,
            retainedOutputs: [destinationBuffer],
            slot: &blurSlot,
            processorName: "motionBlur",
            megapixels: (Double(width) * Double(height)) / 1_000_000.0
        ) else {
            return nil
        }

        blurSlot.hasSubmitted = true
        blurSlot.lastPair = (previousTime ?? .invalid, nextTime ?? .invalid)
        let output = CIImage(cvPixelBuffer: destinationBuffer, options: [.colorSpace: GradeEngine.rec709])
            .cropped(to: originBounds)
        return output.transformed(by: CGAffineTransform(translationX: targetRect.minX, y: targetRect.minY))
    }

    /// Temporal noise reduction (macOS 26+). `previous`/`next` are in ascending presentation-time order.
    /// `strength` 0...1 -> `filterStrength`. Returns `nil` when unsupported/invalid/timed out.
    func temporalDenoise(
        current: CIImage,
        currentTime: CMTime,
        previous: [(image: CIImage, time: CMTime)],
        next: [(image: CIImage, time: CMTime)],
        strength: Double,
        isDiscontinuity: Bool,
        context: CIContext
    ) -> CIImage? {
        guard #available(macOS 26.0, *),
              VTTemporalNoiseFilterConfiguration.isSupported,
              strength.isFinite else {
            return nil
        }

        let clampedStrength = min(1.0, max(0.0, strength))
        guard clampedStrength > 0 else {
            return nil
        }

        guard let (targetRect, width, height) = validatedIntegralExtent(current) else {
            return nil
        }

        var validatedPrevious: [(image: CIImage, rect: CGRect, time: CMTime)] = []
        validatedPrevious.reserveCapacity(previous.count)
        for entry in previous {
            guard let (rect, w, h) = validatedIntegralExtent(entry.image),
                  w == width, h == height else {
                return nil
            }
            validatedPrevious.append((entry.image, rect, entry.time))
        }

        var validatedNext: [(image: CIImage, rect: CGRect, time: CMTime)] = []
        validatedNext.reserveCapacity(next.count)
        for entry in next {
            guard let (rect, w, h) = validatedIntegralExtent(entry.image),
                  w == width, h == height else {
                return nil
            }
            validatedNext.append((entry.image, rect, entry.time))
        }

        // Fail closed: only use formats we can populate exactly (a known uncompressed format,
        // or a compressed format with a known uncompressed staging equivalent). Rendering
        // directly into an unmapped compressed surface corrupts gradients (see staging helper).
        guard let sourcePixelFormat = VTTemporalNoiseFilterConfiguration.supportedSourcePixelFormats.first(where: { candidate in
            uncompressedStagingFormat(for: candidate) != nil
                || candidate == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                || candidate == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || candidate == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                || candidate == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        }) else {
            return nil
        }

        guard let (processor, configuration) = ensureTemporalDenoiseSession(
            width: width,
            height: height,
            sourcePixelFormat: sourcePixelFormat
        ) else {
            return nil
        }

        let cappedPrevious: [(image: CIImage, rect: CGRect, time: CMTime)]
        if let maxPrevious = configuration.previousFrameCount {
            cappedPrevious = maxPrevious > 0 ? Array(validatedPrevious.suffix(maxPrevious)) : []
        } else {
            cappedPrevious = validatedPrevious
        }

        let cappedNext: [(image: CIImage, rect: CGRect, time: CMTime)]
        if let maxNext = configuration.nextFrameCount {
            cappedNext = maxNext > 0 ? Array(validatedNext.prefix(maxNext)) : []
        } else {
            cappedNext = validatedNext
        }

        guard !cappedPrevious.isEmpty || !cappedNext.isEmpty else {
            return nil
        }

        let originBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let sourceAttrs = configuration.sourcePixelBufferAttributes

        let currentAtOrigin = current.transformed(by: CGAffineTransform(translationX: -targetRect.minX, y: -targetRect.minY))
        guard let currentPrepared = renderTemporalDenoiseInputBuffer(
            currentAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: sourcePixelFormat,
            attributes: sourceAttrs,
            context: context
        ),
        let currentFrame = VTFrameProcessorFrame(buffer: currentPrepared, presentationTimeStamp: currentTime) else {
            return nil
        }

        var previousFrames: [VTFrameProcessorFrame] = []
        previousFrames.reserveCapacity(cappedPrevious.count)
        for entry in cappedPrevious {
            let atOrigin = entry.image.transformed(by: CGAffineTransform(translationX: -entry.rect.minX, y: -entry.rect.minY))
            guard let prepared = renderTemporalDenoiseInputBuffer(
                atOrigin,
                bounds: originBounds,
                width: width,
                height: height,
                pixelFormat: sourcePixelFormat,
                attributes: sourceAttrs,
                context: context
            ),
            let frame = VTFrameProcessorFrame(buffer: prepared, presentationTimeStamp: entry.time) else {
                return nil
            }
            previousFrames.append(frame)
        }

        var nextFrames: [VTFrameProcessorFrame] = []
        nextFrames.reserveCapacity(cappedNext.count)
        for entry in cappedNext {
            let atOrigin = entry.image.transformed(by: CGAffineTransform(translationX: -entry.rect.minX, y: -entry.rect.minY))
            guard let prepared = renderTemporalDenoiseInputBuffer(
                atOrigin,
                bounds: originBounds,
                width: width,
                height: height,
                pixelFormat: sourcePixelFormat,
                attributes: sourceAttrs,
                context: context
            ),
            let frame = VTFrameProcessorFrame(buffer: prepared, presentationTimeStamp: entry.time) else {
                return nil
            }
            nextFrames.append(frame)
        }

        let destAttrs = configuration.destinationPixelBufferAttributes
        let destSpec = flowBufferSpec(
            from: destAttrs,
            fallbackWidth: width,
            fallbackHeight: height,
            fallbackFormat: sourcePixelFormat
        )
        guard let destinationBuffer = allocatePixelBuffer(
            width: destSpec.width,
            height: destSpec.height,
            pixelFormat: destSpec.pixelFormat,
            requiredAttributes: destAttrs
        ) else {
            return nil
        }
        attachRec709ColorMetadata(to: destinationBuffer)

        guard let destFrame = VTFrameProcessorFrame(buffer: destinationBuffer, presentationTimeStamp: currentTime) else {
            return nil
        }

        guard let parameters = VTTemporalNoiseFilterParameters(
            sourceFrame: currentFrame,
            nextFrames: nextFrames,
            previousFrames: previousFrames,
            destinationFrame: destFrame,
            filterStrength: Float(clampedStrength),
            hasDiscontinuity: isDiscontinuity || !temporalDenoiseSlot.hasSubmitted
        ) else {
            return nil
        }

        guard runProcess(
            processor: processor,
            parameters: parameters,
            retainedOutputs: [destinationBuffer],
            slot: &temporalDenoiseSlot,
            processorName: "temporalDenoise",
            megapixels: (Double(width) * Double(height)) / 1_000_000.0
        ) else {
            return nil
        }

        temporalDenoiseSlot.hasSubmitted = true
        temporalDenoiseSlot.lastPair = (cappedPrevious.last?.time ?? .invalid, cappedNext.first?.time ?? .invalid)
        let output = CIImage(cvPixelBuffer: destinationBuffer)
            .cropped(to: originBounds)
        return output.transformed(by: CGAffineTransform(translationX: targetRect.minX, y: targetRect.minY))
    }

    /// Super resolution (macOS 26+, 4x on current hardware). Stateful: retains previous input/output
    /// for sequential submission; pass `isDiscontinuity` at cuts. Returns an image at origin (0, 0)
    /// scaled by the configuration's scale factor (downstream placement aligns by extent),
    /// or `nil` when unsupported, asset not ready, oversize (> 1920x1080), or timed out.
    func superResolve(
        _ image: CIImage,
        time: CMTime,
        isDiscontinuity: Bool,
        context: CIContext
    ) -> CIImage? {
        guard #available(macOS 26.0, *),
              VTSuperResolutionScalerConfiguration.isSupported else {
            return nil
        }

        guard let scaleFactor = VTSuperResolutionScalerConfiguration.supportedScaleFactors.first,
              scaleFactor > 0 else {
            return nil
        }

        guard let (targetRect, width, height) = validatedIntegralExtent(image),
              width <= 1920, height <= 1080 else {
            return nil
        }

        guard let (processor, configuration) = ensureSuperResolutionSession(
            width: width,
            height: height,
            scaleFactor: scaleFactor
        ) else {
            return nil
        }

        guard configuration.configurationModelStatus == .ready else {
            return nil
        }

        guard let pixelFormat = preferredPixelFormat(from: configuration.supportedPixelFormats) else {
            return nil
        }

        let originBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let imageAtOrigin = image.transformed(by: CGAffineTransform(translationX: -targetRect.minX, y: -targetRect.minY))
        guard let inputPrepared = renderInputBuffer(
            imageAtOrigin,
            bounds: originBounds,
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            attributes: configuration.sourcePixelBufferAttributes,
            context: context
        ),
        let currentFrame = VTFrameProcessorFrame(buffer: inputPrepared, presentationTimeStamp: time) else {
            return nil
        }

        let destAttrs = configuration.destinationPixelBufferAttributes
        let destSpec = flowBufferSpec(
            from: destAttrs,
            fallbackWidth: width * scaleFactor,
            fallbackHeight: height * scaleFactor,
            fallbackFormat: pixelFormat
        )
        guard let destinationBuffer = allocatePixelBuffer(
            width: destSpec.width,
            height: destSpec.height,
            pixelFormat: destSpec.pixelFormat,
            requiredAttributes: destAttrs
        ),
        let destFrame = VTFrameProcessorFrame(buffer: destinationBuffer, presentationTimeStamp: time) else {
            return nil
        }

        if isDiscontinuity {
            clearSuperResolutionHistory()
        }

        let previousInput = superResolutionPreviousInputFrameStorage as? VTFrameProcessorFrame
        let previousOutput = superResolutionPreviousOutputFrameStorage as? VTFrameProcessorFrame
        let useSequential = !isDiscontinuity
            && superResolutionSlot.hasSubmitted
            && previousInput != nil
            && previousOutput != nil
        let submissionMode: VTSuperResolutionScalerParameters.SubmissionMode = useSequential ? .sequential : .random

        guard let parameters = VTSuperResolutionScalerParameters(
            sourceFrame: currentFrame,
            previousFrame: useSequential ? previousInput : nil,
            previousOutputFrame: useSequential ? previousOutput : nil,
            opticalFlow: nil,
            submissionMode: submissionMode,
            destinationFrame: destFrame
        ) else {
            return nil
        }

        guard runProcess(
            processor: processor,
            parameters: parameters,
            retainedOutputs: [destinationBuffer],
            slot: &superResolutionSlot,
            processorName: "superResolution",
            megapixels: (Double(destSpec.width) * Double(destSpec.height)) / 1_000_000.0
        ) else {
            clearSuperResolutionHistory()
            return nil
        }

        superResolutionSlot.hasSubmitted = true
        superResolutionPreviousInputFrameStorage = currentFrame
        superResolutionPreviousOutputFrameStorage = destFrame
        let destBounds = CGRect(x: 0, y: 0, width: destSpec.width, height: destSpec.height)
        // VTSuperResolutionScaler leaves the alpha channel of 64RGBAHalf outputs as NaN;
        // set alpha to 1.0 so downstream Core Image color matching/premultiplication stays opaque.
        return CIImage(cvPixelBuffer: destinationBuffer, options: [.colorSpace: GradeEngine.rec709])
            .settingAlphaOne(in: destBounds)
            .cropped(to: destBounds)
    }

    // MARK: - Session Management

    @available(macOS 15.4, *)
    private func ensureFlowSession(
        width: Int,
        height: Int,
        quality: FrameProcessingQuality
    ) -> (VTFrameProcessor, VTOpticalFlowConfiguration)? {
        let key = FlowSessionKey(width: width, height: height, quality: quality)
        if flowSlot.key == key,
           let processor = flowSlot.processorStorage as? VTFrameProcessor,
           let config = flowSlot.configurationStorage as? VTOpticalFlowConfiguration {
            return (processor, config)
        }
        flowSlot.end()
        let prioritization: VTOpticalFlowConfiguration.QualityPrioritization
        switch quality {
        case .balanced:
            prioritization = .normal
        case .highQuality:
            prioritization = .quality
        }
        guard let config = VTOpticalFlowConfiguration(
            frameWidth: width,
            frameHeight: height,
            qualityPrioritization: prioritization,
            revision: VTOpticalFlowConfiguration.defaultRevision
        ) else {
            return nil
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            return nil
        }
        flowSlot.processorStorage = processor
        flowSlot.configurationStorage = config
        flowSlot.key = key
        flowSlot.resetSubmissionHistory()
        return (processor, config)
    }

    @available(macOS 15.4, *)
    private func ensureFRCSession(
        width: Int,
        height: Int,
        quality: FrameProcessingQuality,
        usePrecomputedFlow: Bool
    ) -> (VTFrameProcessor, VTFrameRateConversionConfiguration)? {
        let key = FRCSessionKey(
            width: width,
            height: height,
            quality: quality,
            usePrecomputedFlow: usePrecomputedFlow
        )
        if frcSlot.key == key,
           let processor = frcSlot.processorStorage as? VTFrameProcessor,
           let config = frcSlot.configurationStorage as? VTFrameRateConversionConfiguration {
            return (processor, config)
        }
        frcSlot.end()
        let prioritization: VTFrameRateConversionConfiguration.QualityPrioritization
        switch quality {
        case .balanced:
            prioritization = .normal
        case .highQuality:
            prioritization = .quality
        }
        guard let config = VTFrameRateConversionConfiguration(
            frameWidth: width,
            frameHeight: height,
            usePrecomputedFlow: usePrecomputedFlow,
            qualityPrioritization: prioritization,
            revision: VTFrameRateConversionConfiguration.defaultRevision
        ) else {
            return nil
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            return nil
        }
        frcSlot.processorStorage = processor
        frcSlot.configurationStorage = config
        frcSlot.key = key
        frcSlot.resetSubmissionHistory()
        return (processor, config)
    }

    @available(macOS 15.4, *)
    private func ensureBlurSession(
        width: Int,
        height: Int,
        quality: FrameProcessingQuality,
        usePrecomputedFlow: Bool
    ) -> (VTFrameProcessor, VTMotionBlurConfiguration)? {
        let key = MotionBlurSessionKey(
            width: width,
            height: height,
            quality: quality,
            usePrecomputedFlow: usePrecomputedFlow
        )
        if blurSlot.key == key,
           let processor = blurSlot.processorStorage as? VTFrameProcessor,
           let config = blurSlot.configurationStorage as? VTMotionBlurConfiguration {
            return (processor, config)
        }
        blurSlot.end()
        let prioritization: VTMotionBlurConfiguration.QualityPrioritization
        switch quality {
        case .balanced:
            prioritization = .normal
        case .highQuality:
            prioritization = .quality
        }
        guard let config = VTMotionBlurConfiguration(
            frameWidth: width,
            frameHeight: height,
            usePrecomputedFlow: usePrecomputedFlow,
            qualityPrioritization: prioritization,
            revision: VTMotionBlurConfiguration.defaultRevision
        ) else {
            return nil
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            return nil
        }
        blurSlot.processorStorage = processor
        blurSlot.configurationStorage = config
        blurSlot.key = key
        blurSlot.resetSubmissionHistory()
        return (processor, config)
    }

    @available(macOS 26.0, *)
    private func ensureTemporalDenoiseSession(
        width: Int,
        height: Int,
        sourcePixelFormat: OSType
    ) -> (VTFrameProcessor, VTTemporalNoiseFilterConfiguration)? {
        let key = TemporalDenoiseSessionKey(
            width: width,
            height: height,
            sourcePixelFormat: sourcePixelFormat
        )
        if temporalDenoiseSlot.key == key,
           let processor = temporalDenoiseSlot.processorStorage as? VTFrameProcessor,
           let config = temporalDenoiseSlot.configurationStorage as? VTTemporalNoiseFilterConfiguration {
            return (processor, config)
        }
        temporalDenoiseSlot.end()
        guard let config = VTTemporalNoiseFilterConfiguration(
            frameWidth: width,
            frameHeight: height,
            sourcePixelFormat: sourcePixelFormat
        ) else {
            return nil
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            return nil
        }
        temporalDenoiseSlot.processorStorage = processor
        temporalDenoiseSlot.configurationStorage = config
        temporalDenoiseSlot.key = key
        temporalDenoiseSlot.resetSubmissionHistory()
        return (processor, config)
    }

    @available(macOS 26.0, *)
    private func ensureSuperResolutionSession(
        width: Int,
        height: Int,
        scaleFactor: Int
    ) -> (VTFrameProcessor, VTSuperResolutionScalerConfiguration)? {
        let key = SuperResolutionSessionKey(
            width: width,
            height: height,
            scaleFactor: scaleFactor
        )
        if superResolutionSlot.key == key,
           let processor = superResolutionSlot.processorStorage as? VTFrameProcessor,
           let config = superResolutionSlot.configurationStorage as? VTSuperResolutionScalerConfiguration {
            return (processor, config)
        }
        superResolutionSlot.end()
        clearSuperResolutionHistory()
        guard let config = VTSuperResolutionScalerConfiguration(
            frameWidth: width,
            frameHeight: height,
            scaleFactor: scaleFactor,
            inputType: .video,
            usePrecomputedFlow: false,
            qualityPrioritization: .normal,
            revision: VTSuperResolutionScalerConfiguration.defaultRevision
        ) else {
            return nil
        }
        guard config.configurationModelStatus == .ready else {
            return nil
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            return nil
        }
        superResolutionSlot.processorStorage = processor
        superResolutionSlot.configurationStorage = config
        superResolutionSlot.key = key
        superResolutionSlot.resetSubmissionHistory()
        return (processor, config)
    }

    // MARK: - Execution & Pixel Buffer Helpers

    @available(macOS 15.4, *)
    private func runProcess<Key: Equatable>(
        processor: VTFrameProcessor,
        parameters: any VTFrameProcessorParameters,
        retainedOutputs: [AnyObject],
        slot: inout SessionSlot<Key>,
        processorName: String,
        megapixels: Double
    ) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        let completionBox = ProcessCompletionBox(processor: processor, retainedOutputs: retainedOutputs)
        let start = Date()
        processor.process(parameters: parameters) { _, error in
            completionBox.complete(error: error)
            semaphore.signal()
        }
        let waitResult = semaphore.wait(timeout: .now() + .seconds(10))
        let outcome = completionBox.finalizeWait(didTimeOut: waitResult == .timedOut)
        guard waitResult == .success, outcome.finished, !outcome.timedOut, outcome.error == nil else {
            if outcome.timedOut {
                // Request is still in flight inside VideoToolbox: detach without ending the session
                // here (the late callback will end it) so the next call creates a clean session and
                // never races on `processor` or retained output buffers.
                slot.detachTainted()
            } else if waitResult == .timedOut {
                // Callback finished right as the wait expired; safe to retire the slow session now.
                slot.end()
            } else {
                slot.resetSubmissionHistory()
            }
            return false
        }
        let elapsed = max(0.0, Date().timeIntervalSince(start))
        var entry = observedStats[processorName] ?? Stats()
        entry.frames += 1
        entry.seconds += elapsed
        entry.megapixels += max(0.0, megapixels)
        observedStats[processorName] = entry
        return true
    }

    private func validatedIntegralExtent(_ image: CIImage) -> (rect: CGRect, width: Int, height: Int)? {
        let extent = image.extent
        guard !extent.isNull, !extent.isInfinite else {
            return nil
        }
        let rect = extent.integral
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width <= 16_384, rect.height <= 16_384 else {
            return nil
        }
        let width = Int(rect.width)
        let height = Int(rect.height)
        guard width >= 16, height >= 16 else {
            return nil
        }
        return (rect, width, height)
    }

    private func preferredPixelFormat(from supported: [OSType]) -> OSType? {
        if supported.contains(kCVPixelFormatType_64RGBAHalf) {
            return kCVPixelFormatType_64RGBAHalf
        }
        return supported.first
    }

    private func flowBufferSpec(
        from attributes: [String: Any],
        fallbackWidth: Int,
        fallbackHeight: Int,
        fallbackFormat: OSType
    ) -> (width: Int, height: Int, pixelFormat: OSType) {
        let width: Int
        if let w = (attributes[kCVPixelBufferWidthKey as String] as? NSNumber)?.intValue, w > 0 {
            width = w
        } else {
            width = fallbackWidth
        }

        let height: Int
        if let h = (attributes[kCVPixelBufferHeightKey as String] as? NSNumber)?.intValue, h > 0 {
            height = h
        } else {
            height = fallbackHeight
        }

        let pixelFormat: OSType
        if let single = attributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber {
            pixelFormat = single.uint32Value
        } else if let list = attributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber],
                  let first = list.first {
            pixelFormat = first.uint32Value
        } else {
            pixelFormat = fallbackFormat
        }

        return (width, height, pixelFormat)
    }

    private func attachRec709ColorMetadata(to buffer: CVPixelBuffer) {
        let attachments: [CFString: Any] = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        CVBufferSetAttachments(buffer, attachments as CFDictionary, .shouldPropagate)
    }

    private func ensurePixelTransferSession() -> VTPixelTransferSession? {
        if let pixelTransferSession {
            return pixelTransferSession
        }
        var session: VTPixelTransferSession?
        let status = VTPixelTransferSessionCreate(
            allocator: kCFAllocatorDefault,
            pixelTransferSessionOut: &session
        )
        guard status == noErr, let session else {
            return nil
        }
        pixelTransferSession = session
        return session
    }

    /// Returns the matching uncompressed YCbCr staging format when `pixelFormat` is a compressed
    /// surface. `CIContext.render` directly into Apple HTPC-compressed surfaces (`&8v0`) corrupts
    /// gradients across tile boundaries, whereas rendering to uncompressed `420v`/`420f` and
    /// transferring via `VTPixelTransferSession` produces bit-exact compressed surfaces.
    private func uncompressedStagingFormat(for pixelFormat: OSType) -> OSType? {
        switch pixelFormat {
        case kCVPixelFormatType_Lossless_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_Lossy_420YpCbCr8BiPlanarVideoRange:
            return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case kCVPixelFormatType_Lossless_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_Lossy_420YpCbCr8BiPlanarFullRange:
            return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case kCVPixelFormatType_Lossless_420YpCbCr10PackedBiPlanarVideoRange,
             kCVPixelFormatType_Lossy_420YpCbCr10PackedBiPlanarVideoRange:
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case kCVPixelFormatType_Lossless_420YpCbCr10PackedBiPlanarFullRange:
            return kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        default:
            return nil
        }
    }

    private func renderTemporalDenoiseInputBuffer(
        _ image: CIImage,
        bounds: CGRect,
        width: Int,
        height: Int,
        pixelFormat: OSType,
        attributes: [String: Any],
        context: CIContext
    ) -> CVPixelBuffer? {
        guard let target = allocatePixelBuffer(
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            requiredAttributes: attributes
        ) else {
            return nil
        }
        attachRec709ColorMetadata(to: target)

        if let stagingFormat = uncompressedStagingFormat(for: pixelFormat) {
            guard let staging = allocatePixelBuffer(
                width: width,
                height: height,
                pixelFormat: stagingFormat,
                requiredAttributes: [:]
            ),
            let transferSession = ensurePixelTransferSession() else {
                return nil
            }
            attachRec709ColorMetadata(to: staging)
            context.render(image, to: staging, bounds: bounds, colorSpace: GradeEngine.rec709)
            guard VTPixelTransferSessionTransferImage(transferSession, from: staging, to: target) == noErr else {
                return nil
            }
            return target
        }

        context.render(image, to: target, bounds: bounds, colorSpace: GradeEngine.rec709)
        return target
    }

    private func renderInputBuffer(
        _ image: CIImage,
        bounds: CGRect,
        width: Int,
        height: Int,
        pixelFormat: OSType,
        attributes: [String: Any],
        context: CIContext
    ) -> CVPixelBuffer? {
        guard let copy = allocatePixelBuffer(
            width: width,
            height: height,
            pixelFormat: pixelFormat,
            requiredAttributes: attributes
        ) else {
            return nil
        }
        // Matches OpticalFlowSession.renderInputBuffer; IOSurface fencing orders the
        // VideoToolbox read after this render without an explicit GPU wait.
        context.render(image, to: copy, bounds: bounds, colorSpace: GradeEngine.rec709)
        return copy
    }

    private func allocatePixelBuffer(
        width: Int,
        height: Int,
        pixelFormat: OSType,
        requiredAttributes: [String: Any]
    ) -> CVPixelBuffer? {
        let base: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var resolvedCF: CFDictionary?
        let status = CVPixelBufferCreateResolvedAttributesDictionary(
            kCFAllocatorDefault,
            [base as CFDictionary, requiredAttributes as CFDictionary] as CFArray,
            &resolvedCF
        )
        let finalAttrs: CFDictionary = (status == kCVReturnSuccess ? resolvedCF : nil) ?? (base as CFDictionary)
        var buffer: CVPixelBuffer?
        let createStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            pixelFormat,
            finalAttrs,
            &buffer
        )
        guard createStatus == kCVReturnSuccess else {
            return nil
        }
        return buffer
    }

    // MARK: - Shared Chain Helpers

    /// Applies temporal denoise when the grade requests it. Returns the (possibly unchanged)
    /// image and whether temporal denoise actually ran (callers then skip spatial denoise).
    func denoiseIfNeeded(
        current: CIImage,
        currentTime: CMTime,
        previous: (image: CIImage, time: CMTime)?,
        next: (image: CIImage, time: CMTime)?,
        picture: PictureAdjustments,
        isDiscontinuity: Bool,
        sourceIsHDR: Bool,
        context: CIContext
    ) -> (image: CIImage, applied: Bool) {
        let strength = PictureAdjustments.clamp(picture.noiseReduction, to: 0...1)
        guard picture.temporalNoiseReduction, strength > 0, !sourceIsHDR else {
            return (current, false)
        }
        var previousEntries: [(image: CIImage, time: CMTime)] = []
        if let previous, previous.time.isNumeric {
            previousEntries.append(previous)
        }
        var nextEntries: [(image: CIImage, time: CMTime)] = []
        if let next, next.time.isNumeric {
            nextEntries.append(next)
        }
        if let denoised = temporalDenoise(
            current: current,
            currentTime: currentTime,
            previous: previousEntries,
            next: nextEntries,
            strength: strength,
            isDiscontinuity: isDiscontinuity,
            context: context
        ) {
            return (denoised, true)
        }
        return (current, false)
    }

    /// Applies synthetic motion blur when the grade requests it; returns current unchanged otherwise.
    func blurIfNeeded(
        current: CIImage,
        currentTime: CMTime,
        previous: (image: CIImage, time: CMTime)?,
        next: (image: CIImage, time: CMTime)?,
        picture: PictureAdjustments,
        isDiscontinuity: Bool,
        quality: FrameProcessingQuality,
        nextFlow: VTPrecomputedFlow? = nil,
        previousFlow: VTPrecomputedFlow? = nil,
        context: CIContext
    ) -> CIImage {
        let strength = PictureAdjustments.clamp(picture.motionBlur, to: 0...1)
        guard strength > 0 else {
            return current
        }
        if let blurred = motionBlur(
            current: current,
            currentTime: currentTime,
            previous: previous?.image,
            previousTime: previous?.time,
            next: next?.image,
            nextTime: next?.time,
            strength: strength,
            isDiscontinuity: isDiscontinuity,
            quality: quality,
            nextFlow: nextFlow,
            previousFlow: previousFlow,
            context: context
        ) {
            return blurred
        }
        return current
    }

    /// Computes or reuses the cached bidirectional `VTOpticalFlow` for `(previous, next)` so repeated
    /// sub-frame phases (e.g. 24 -> 60 fps FRC) and combined FRC + Motion Blur passes never compute
    /// optical flow twice for the same source frame pair.
    func sharedOpticalFlow(
        previous: CIImage,
        previousTime: CMTime,
        next: CIImage,
        nextTime: CMTime,
        isDiscontinuity: Bool,
        quality: FrameProcessingQuality,
        context: CIContext
    ) -> (flow: VTPrecomputedFlow, reused: Bool)? {
        guard let (_, width, height) = validatedIntegralExtent(previous),
              let (_, nextWidth, nextHeight) = validatedIntegralExtent(next),
              nextWidth == width, nextHeight == height else {
            return nil
        }
        let key = CachedFlowKey(
            previousTime: previousTime,
            nextTime: nextTime,
            width: width,
            height: height,
            quality: quality
        )
        if !isDiscontinuity, let cached = cachedFlowEntry, cached.key == key {
            return (cached.flow, true)
        }
        guard let computed = opticalFlow(
            previous: previous,
            previousTime: previousTime,
            next: next,
            nextTime: nextTime,
            isDiscontinuity: isDiscontinuity,
            quality: quality,
            context: context
        ) else {
            cachedFlowEntry = nil
            return nil
        }
        cachedFlowEntry = (key, computed)
        return (computed, false)
    }

    /// Runs optical-flow Frame Rate Conversion and/or synthetic Motion Blur while sharing precomputed
    /// `VTOpticalFlow` buffers across stages and repeated sub-frame phases.
    /// Safe on macOS 14+: gracefully degrades to linear frame blending / unblurred current when
    /// `VTFrameProcessor` is unavailable or unsupported on the host.
    func processFrameRateAndMotionBlur(
        current: CIImage,
        currentTime: CMTime,
        previous: (image: CIImage, time: CMTime)?,
        next: (image: CIImage, time: CMTime)?,
        interpolationPhase: Double?,
        frameRateMode: FrameRateConversionMode,
        motionBlurStrength: Double,
        isDiscontinuity: Bool,
        quality: FrameProcessingQuality,
        context: CIContext
    ) -> (image: CIImage, interpolated: Bool, motionBlurred: Bool, reusedOpticalFlow: Bool) {
        let validPhase: Double? = interpolationPhase.flatMap { p in
            (p.isFinite && p > 1e-4 && p < 1.0 - 1e-4) ? p : nil
        }
        let wantsFRC = (frameRateMode == .opticalFlow) && (next != nil) && (validPhase != nil)
        let clampedBlur = motionBlurStrength.isFinite ? PictureAdjustments.clamp(motionBlurStrength, to: 0...1) : 0.0
        let wantsBlur = clampedBlur > 0.0

        var sharedNextFlow: VTPrecomputedFlow?
        var reusedFlow = false

        // Precompute/reuse bidirectional optical flow once per `(current, next)` pair whenever
        // optical-flow FRC is active (covering multi-phase FRC and combined FRC + Motion Blur).
        if let next, wantsFRC {
            if let entry = sharedOpticalFlow(
                previous: current,
                previousTime: currentTime,
                next: next.image,
                nextTime: next.time,
                isDiscontinuity: isDiscontinuity,
                quality: quality,
                context: context
            ) {
                sharedNextFlow = entry.flow
                reusedFlow = entry.reused
            }
        } else if let next, wantsBlur, let cached = cachedFlowEntry,
                  !isDiscontinuity,
                  let (_, w, h) = validatedIntegralExtent(current),
                  cached.key == CachedFlowKey(
                    previousTime: currentTime,
                    nextTime: next.time,
                    width: w,
                    height: h,
                    quality: quality
                  ) {
            sharedNextFlow = cached.flow
            reusedFlow = true
        }

        var working = current
        var workingTime = currentTime
        var didInterpolate = false

        if wantsFRC, let next, let phase = validPhase {
            if let synthesized = interpolate(
                previous: current,
                previousTime: currentTime,
                next: next.image,
                nextTime: next.time,
                phase: phase,
                isDiscontinuity: isDiscontinuity,
                quality: quality,
                precomputedFlow: sharedNextFlow,
                context: context
            ) {
                working = synthesized
                didInterpolate = true
                let interpSeconds = currentTime.seconds + (next.time.seconds - currentTime.seconds) * phase
                if interpSeconds.isFinite {
                    workingTime = CMTime(seconds: interpSeconds, preferredTimescale: max(600, currentTime.timescale))
                }
            } else {
                working = SlowMotionSynthesizer.blendLinear(previous: current, next: next.image, phase: phase)
                didInterpolate = true
            }
        }

        var didBlur = false
        if wantsBlur {
            // When `working` is the un-interpolated `current` frame, `sharedNextFlow` is its exact forward/backward
            // flow to `next`. When `working` is an interpolated mid-frame, pass `current` as its previous neighbor
            // so motion blur aligns to the synthesized timestamp.
            let blurPrev = didInterpolate ? (image: current, time: currentTime) : previous
            let blurNextFlow = didInterpolate ? nil : sharedNextFlow
            if let blurred = motionBlur(
                current: working,
                currentTime: workingTime,
                previous: blurPrev?.image,
                previousTime: blurPrev?.time,
                next: next?.image,
                nextTime: next?.time,
                strength: clampedBlur,
                isDiscontinuity: isDiscontinuity,
                quality: quality,
                nextFlow: blurNextFlow,
                previousFlow: nil,
                context: context
            ) {
                working = blurred
                didBlur = true
            }
        }

        return (working, didInterpolate, didBlur, reusedFlow)
    }
}
