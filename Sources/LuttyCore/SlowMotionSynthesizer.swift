import CoreImage
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import os
import VideoToolbox

/// Runtime availability of hardware optical-flow frame synthesis (`VTFrameRateConversionConfiguration`).
public struct SlowMotionCapability: Equatable, Sendable {
    public let opticalFlowAvailable: Bool
    public let fallbackReason: String?

    public init(opticalFlowAvailable: Bool, fallbackReason: String?) {
        self.opticalFlowAvailable = opticalFlowAvailable
        self.fallbackReason = fallbackReason
    }

    public static var current: SlowMotionCapability {
        if #available(macOS 15.4, *) {
            if VTFrameRateConversionConfiguration.isSupported {
                return SlowMotionCapability(opticalFlowAvailable: true, fallbackReason: nil)
            }
            return SlowMotionCapability(
                opticalFlowAvailable: false,
                fallbackReason: "Optical Flow is unavailable on this hardware; using Frame Blend instead."
            )
        }
        return SlowMotionCapability(
            opticalFlowAvailable: false,
            fallbackReason: "Optical Flow requires macOS 15.4 or later; using Frame Blend instead."
        )
    }
}

/// Shared slow-motion frame synthesis used identically by export and frame capture.
public enum SlowMotionSynthesizer {
    private static let extendedLinearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)

    /// Linear-light weighted blend of `previous` and `next` in extended linear sRGB
    /// using warning-free `CIColorMatrix` + `CIAdditionCompositing` (zero deprecated `CIColorKernel`),
    /// preserving alpha = 1.0 and extended HDR values (> 1.0).
    public static func blendLinear(previous: CIImage, next: CIImage, phase: Double) -> CIImage {
        let clamped = phase.isFinite ? min(1.0, max(0.0, phase)) : 0.0
        if clamped <= 1e-6 { return previous }
        if clamped >= 1.0 - 1e-6 { return next }

        let linearPrev = Self.extendedLinearSRGB.flatMap { previous.matchedFromWorkingSpace(to: $0) } ?? previous
        let linearNext = Self.extendedLinearSRGB.flatMap { next.matchedFromWorkingSpace(to: $0) } ?? next

        let wPrev = CGFloat(1.0 - clamped)
        let wNext = CGFloat(clamped)

        // Core Image's CIColorMatrix operates on unpremultiplied channels and premultiplies by the output alpha.
        // Scaling alpha by wPrev and wNext produces premultiplied (wPrev*prev, wPrev) and (wNext*next, wNext),
        // whose CIAdditionCompositing sum is exact linear (wPrev*prev + wNext*next, 1.0).
        let weightedPrev = linearPrev.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: wPrev),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
        let weightedNext = linearNext.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: wNext),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
        let linearSum = weightedNext
            .applyingFilter("CIAdditionCompositing", parameters: [
                kCIInputBackgroundImageKey: weightedPrev,
            ])
            .cropped(to: previous.extent)
        return Self.extendedLinearSRGB.flatMap { linearSum.matchedToWorkingSpace(from: $0) } ?? linearSum
    }

    /// Resolves the effective slow-motion method for a segment at a given instantaneous rate.
    public static func effectiveMethod(for segment: TimelineSegment, instantaneousRate: Double) -> SlowMotionMethod {
        guard segment.kind == .clip, !segment.isConformed,
              instantaneousRate.isFinite, instantaneousRate > 0, instantaneousRate < 1.0 - 1e-6 else {
            return .nearest
        }
        return segment.slowMotionMethod
    }
}

/// Reusable serial-queue-owned VideoToolbox optical-flow frame rate conversion session.
/// Falls back cleanly (returning `nil`) when macOS < 15.4, unsupported hardware, or incompatible buffers.
final class OpticalFlowSession {
    @available(macOS 15.4, *)
    private final class ProcessCompletionBox: @unchecked Sendable {
        private struct State: Sendable {
            var finished = false
            var timedOut = false
            var error: (any Error)?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let processor: VTFrameProcessor
        private let retainedDestination: CVPixelBuffer

        init(processor: VTFrameProcessor, destinationBuffer: CVPixelBuffer) {
            self.processor = processor
            self.retainedDestination = destinationBuffer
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
            withExtendedLifetime(retainedDestination) {}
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

    private var activeDimensions: (width: Int, height: Int)?
    private var lastPair: (CMTime, CMTime)?
    private var processorStorage: AnyObject?
    private var configurationStorage: AnyObject?

    init() {}

    deinit {
        endSession()
    }

    func endSession() {
        if #available(macOS 15.4, *) {
            if let processor = processorStorage as? VTFrameProcessor {
                processor.endSession()
            }
        }
        detachTaintedSession()
    }

    private func detachTaintedSession() {
        processorStorage = nil
        configurationStorage = nil
        activeDimensions = nil
        lastPair = nil
    }

    /// Interpolates two already-presented working-space (`GradeEngine.rec709`) `CIImage` frames
    /// via VideoToolbox optical flow, preserving HDR/Log/P3 color accuracy and clean-aperture geometry.
    func interpolate(
        previous: CIImage,
        previousTime: CMTime,
        next: CIImage,
        nextTime: CMTime,
        phase: Double,
        isDiscontinuity: Bool,
        context: CIContext
    ) -> CIImage? {
        guard #available(macOS 15.4, *),
              VTFrameRateConversionConfiguration.isSupported,
              phase.isFinite, phase > 1e-4, phase < 1.0 - 1e-4 else {
            return nil
        }

        let targetRect = previous.extent.integral
        let nextRect = next.extent.integral
        let width = Int(targetRect.width)
        let height = Int(targetRect.height)
        guard width >= 16, height >= 16,
              Int(nextRect.width) == width,
              Int(nextRect.height) == height else {
            return nil
        }

        guard let (processor, configuration) = ensureSession(width: width, height: height) else {
            return nil
        }

        let supportedFormats = configuration.supportedPixelFormats
        let pixelFormat: OSType
        if supportedFormats.contains(kCVPixelFormatType_64RGBAHalf) {
            pixelFormat = kCVPixelFormatType_64RGBAHalf
        } else if let first = supportedFormats.first {
            pixelFormat = first
        } else {
            return nil
        }

        let originBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let prevAtOrigin = previous.transformed(by: CGAffineTransform(translationX: -targetRect.minX, y: -targetRect.minY))
        let nextAtOrigin = next.transformed(by: CGAffineTransform(translationX: -nextRect.minX, y: -nextRect.minY))

        guard let prevPrepared = renderInputBuffer(prevAtOrigin, bounds: originBounds,
                                                   width: width, height: height,
                                                   pixelFormat: pixelFormat,
                                                   attributes: configuration.sourcePixelBufferAttributes,
                                                   context: context),
              let nextPrepared = renderInputBuffer(nextAtOrigin, bounds: originBounds,
                                                   width: width, height: height,
                                                   pixelFormat: pixelFormat,
                                                   attributes: configuration.sourcePixelBufferAttributes,
                                                   context: context) else {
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

        let interpSeconds = previousTime.seconds + (nextTime.seconds - previousTime.seconds) * phase
        let destPTS = CMTime(seconds: interpSeconds, preferredTimescale: max(600, previousTime.timescale))

        guard let prevFrame = VTFrameProcessorFrame(buffer: prevPrepared, presentationTimeStamp: previousTime),
              let nextFrame = VTFrameProcessorFrame(buffer: nextPrepared, presentationTimeStamp: nextTime),
              let destFrame = VTFrameProcessorFrame(buffer: destinationBuffer, presentationTimeStamp: destPTS) else {
            return nil
        }

        let submissionMode: VTFrameRateConversionParameters.SubmissionMode
        if isDiscontinuity || lastPair == nil {
            submissionMode = .random
        } else if let last = lastPair, last.0 == previousTime && last.1 == nextTime {
            submissionMode = .sequentialReferencesUnchanged
        } else {
            submissionMode = .sequential
        }

        guard let parameters = VTFrameRateConversionParameters(
            sourceFrame: prevFrame,
            nextFrame: nextFrame,
            opticalFlow: nil,
            interpolationPhase: [Float(phase)],
            submissionMode: submissionMode,
            destinationFrames: [destFrame]
        ) else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        let completionBox = ProcessCompletionBox(processor: processor, destinationBuffer: destinationBuffer)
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
                // never races on `processor` or `destinationBuffer`.
                detachTaintedSession()
            } else if waitResult == .timedOut {
                // Callback finished right as the wait expired; safe to retire the slow session now.
                endSession()
            } else {
                lastPair = nil
            }
            return nil
        }

        lastPair = (previousTime, nextTime)
        let output = CIImage(cvPixelBuffer: destinationBuffer, options: [.colorSpace: GradeEngine.rec709])
            .cropped(to: originBounds)
        return output.transformed(by: CGAffineTransform(translationX: targetRect.minX, y: targetRect.minY))
    }

    @available(macOS 15.4, *)
    private func ensureSession(width: Int, height: Int) -> (VTFrameProcessor, VTFrameRateConversionConfiguration)? {
        if let active = activeDimensions, active.width == width, active.height == height,
           let processor = processorStorage as? VTFrameProcessor,
           let config = configurationStorage as? VTFrameRateConversionConfiguration {
            return (processor, config)
        }
        endSession()
        guard let config = VTFrameRateConversionConfiguration(
            frameWidth: width,
            frameHeight: height,
            usePrecomputedFlow: false,
            qualityPrioritization: .normal,
            revision: .revision1
        ) else {
            return nil
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            return nil
        }
        processorStorage = processor
        configurationStorage = config
        activeDimensions = (width, height)
        lastPair = nil
        return (processor, config)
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
        guard let copy = allocatePixelBuffer(width: width, height: height, pixelFormat: pixelFormat,
                                             requiredAttributes: attributes) else {
            return nil
        }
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
