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

    private var flowSlot = SessionSlot<FlowSessionKey>()
    private var frcSlot = SessionSlot<FRCSessionKey>()
    private var blurSlot = SessionSlot<MotionBlurSessionKey>()

    init() {}

    deinit {
        endAllSessions()
    }

    func endAllSessions() {
        flowSlot.end()
        frcSlot.end()
        blurSlot.end()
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
            slot: &flowSlot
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
            slot: &frcSlot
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
            slot: &blurSlot
        ) else {
            return nil
        }

        blurSlot.hasSubmitted = true
        blurSlot.lastPair = (previousTime ?? .invalid, nextTime ?? .invalid)
        let output = CIImage(cvPixelBuffer: destinationBuffer, options: [.colorSpace: GradeEngine.rec709])
            .cropped(to: originBounds)
        return output.transformed(by: CGAffineTransform(translationX: targetRect.minX, y: targetRect.minY))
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

    // MARK: - Execution & Pixel Buffer Helpers

    @available(macOS 15.4, *)
    private func runProcess<Key: Equatable>(
        processor: VTFrameProcessor,
        parameters: any VTFrameProcessorParameters,
        retainedOutputs: [AnyObject],
        slot: inout SessionSlot<Key>
    ) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        let completionBox = ProcessCompletionBox(processor: processor, retainedOutputs: retainedOutputs)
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
}
