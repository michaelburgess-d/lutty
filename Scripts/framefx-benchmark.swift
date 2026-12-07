#!/usr/bin/env swift
// Repeatable standalone benchmark for VideoToolbox VTFrameProcessor effects.
// Does not import LuttyCore; mirrors VTFrameProcessorPipeline session setup and
// times steady-state processor.process + completion wait (median of >= 20 runs
// after 3 warmups) on synthetic moving-bar frames rendered via CIContext.
//
// Usage:
//   swift Scripts/framefx-benchmark.swift
// Or compiled for minimal script-interpreter overhead:
//   xcrun swiftc -O Scripts/framefx-benchmark.swift -o /tmp/framefx-benchmark && /tmp/framefx-benchmark

import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Dispatch
import Foundation
import VideoToolbox

let warmupCount = 3
let measuredCount = 25

let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!
let ciContext = CIContext(options: [.workingColorSpace: rec709, .cacheIntermediates: false])

func chipName() -> String {
    var size = 0
    guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
        return "unknown-chip"
    }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else {
        return "unknown-chip"
    }
    let bytes: [UInt8]
    if let nul = buf.firstIndex(of: 0) {
        bytes = buf[..<nul].map { UInt8(bitPattern: $0) }
    } else {
        bytes = buf.map { UInt8(bitPattern: $0) }
    }
    let trimmed = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "unknown-chip" : trimmed
}

func median(_ values: [Double]) -> Double {
    precondition(!values.isEmpty)
    let sorted = values.sorted()
    let mid = sorted.count / 2
    if sorted.count % 2 == 1 {
        return sorted[mid]
    }
    return 0.5 * (sorted[mid - 1] + sorted[mid])
}

func fourCC(_ format: OSType) -> String {
    let bytes: [UInt8] = [
        UInt8((format >> 24) & 0xFF),
        UInt8((format >> 16) & 0xFF),
        UInt8((format >> 8) & 0xFF),
        UInt8(format & 0xFF),
    ]
    return String(decoding: bytes, as: UTF8.self)
}

func preferredPixelFormat(from supported: [OSType]) -> OSType? {
    if supported.contains(kCVPixelFormatType_64RGBAHalf) {
        return kCVPixelFormatType_64RGBAHalf
    }
    return supported.first
}

func uncompressedStagingFormat(for pixelFormat: OSType) -> OSType? {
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

func attachRec709ColorMetadata(to buffer: CVPixelBuffer) {
    let attachments: [CFString: Any] = [
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ]
    CVBufferSetAttachments(buffer, attachments as CFDictionary, .shouldPropagate)
}

func bufferSpec(
    from attributes: [String: Any],
    fallbackWidth: Int,
    fallbackHeight: Int,
    fallbackFormat: OSType
) -> (width: Int, height: Int, pixelFormat: OSType) {
    let width = (attributes[kCVPixelBufferWidthKey as String] as? NSNumber)?.intValue ?? fallbackWidth
    let height = (attributes[kCVPixelBufferHeightKey as String] as? NSNumber)?.intValue ?? fallbackHeight
    let pixelFormat: OSType
    if let single = attributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber {
        pixelFormat = single.uint32Value
    } else if let list = attributes[kCVPixelBufferPixelFormatTypeKey as String] as? [NSNumber],
              let first = list.first {
        pixelFormat = first.uint32Value
    } else {
        pixelFormat = fallbackFormat
    }
    return (width > 0 ? width : fallbackWidth, height > 0 ? height : fallbackHeight, pixelFormat)
}

func allocatePixelBuffer(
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
    guard createStatus == kCVReturnSuccess else { return nil }
    return buffer
}

func syncPixelBuffer(_ buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
}

/// Synthetic moving-bar frame over a subtle gradient background via Core Image.
func makeMovingBarImage(width: Int, height: Int, frameIndex: Int, addNoise: Bool = false) -> CIImage {
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let gradient = CIFilter(name: "CILinearGradient", parameters: [
        "inputPoint0": CIVector(x: 0, y: 0),
        "inputColor0": CIColor(red: 0.10, green: 0.14, blue: 0.22, alpha: 1.0),
        "inputPoint1": CIVector(x: CGFloat(width), y: CGFloat(height)),
        "inputColor1": CIColor(red: 0.24, green: 0.28, blue: 0.36, alpha: 1.0),
    ])!.outputImage!.cropped(to: bounds)

    let barWidth = max(16, width / 16)
    let step = max(4, width / 60)
    let maxTravel = max(1, width - barWidth - 20)
    let barX = 10 + ((frameIndex * step) % maxTravel)
    let barRect = CGRect(x: barX, y: height / 8, width: barWidth, height: (height * 3) / 4)
    let bar = CIImage(color: CIColor(red: 0.92, green: 0.86, blue: 0.72, alpha: 1.0)).cropped(to: barRect)

    var composed = bar.composited(over: gradient).cropped(to: bounds)
    if addNoise, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
        let shifted = noise
            .transformed(by: CGAffineTransform(translationX: CGFloat(frameIndex * 37), y: CGFloat(frameIndex * 19)))
            .cropped(to: bounds)
        let scaledNoise = shifted.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.08, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.08, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.08, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.08),
        ])
        composed = scaledNoise.composited(over: composed).cropped(to: bounds)
    }
    return composed
}

func renderRGhABuffer(
    width: Int,
    height: Int,
    frameIndex: Int,
    pixelFormat: OSType,
    attributes: [String: Any]
) -> CVPixelBuffer? {
    guard let buffer = allocatePixelBuffer(
        width: width,
        height: height,
        pixelFormat: pixelFormat,
        requiredAttributes: attributes
    ) else { return nil }
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let image = makeMovingBarImage(width: width, height: height, frameIndex: frameIndex)
    ciContext.render(image, to: buffer, bounds: bounds, colorSpace: rec709)
    syncPixelBuffer(buffer)
    return buffer
}

func renderTNFBuffer(
    width: Int,
    height: Int,
    frameIndex: Int,
    pixelFormat: OSType,
    attributes: [String: Any],
    transferSession: VTPixelTransferSession?
) -> (buffer: CVPixelBuffer, stagingMs: Double)? {
    guard let target = allocatePixelBuffer(
        width: width,
        height: height,
        pixelFormat: pixelFormat,
        requiredAttributes: attributes
    ) else { return nil }
    attachRec709ColorMetadata(to: target)
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let image = makeMovingBarImage(width: width, height: height, frameIndex: frameIndex, addNoise: true)

    let stageStart = Date()
    if let stagingFormat = uncompressedStagingFormat(for: pixelFormat) {
        guard let staging = allocatePixelBuffer(
            width: width,
            height: height,
            pixelFormat: stagingFormat,
            requiredAttributes: [:]
        ),
        let transferSession else { return nil }
        attachRec709ColorMetadata(to: staging)
        ciContext.render(image, to: staging, bounds: bounds, colorSpace: rec709)
        guard VTPixelTransferSessionTransferImage(transferSession, from: staging, to: target) == noErr else {
            return nil
        }
        syncPixelBuffer(target)
        let stagingMs = Date().timeIntervalSince(stageStart) * 1000.0
        return (target, stagingMs)
    }

    ciContext.render(image, to: target, bounds: bounds, colorSpace: rec709)
    syncPixelBuffer(target)
    let stagingMs = Date().timeIntervalSince(stageStart) * 1000.0
    return (target, stagingMs)
}

@available(macOS 15.4, *)
func runTimedProcess(processor: VTFrameProcessor, parameters: any VTFrameProcessorParameters) -> Double? {
    let semaphore = DispatchSemaphore(value: 0)
    var processError: (any Error)?
    let start = Date()
    processor.process(parameters: parameters) { _, error in
        processError = error
        semaphore.signal()
    }
    let waitResult = semaphore.wait(timeout: .now() + .seconds(15))
    let elapsedMs = Date().timeIntervalSince(start) * 1000.0
    guard waitResult == .success, processError == nil else {
        return nil
    }
    return elapsedMs
}

struct BenchmarkRow {
    let effect: String
    let size: String
    let quality: String
    let msPerFrame: Double?
    let msPerMP: Double?
    let basis: String
    let note: String?
}

@available(macOS 15.4, *)
func benchmarkFRC(
    width: Int,
    height: Int,
    quality: VTFrameRateConversionConfiguration.QualityPrioritization,
    qualityLabel: String
) -> BenchmarkRow {
    let sizeLabel = "\(width)x\(height)"
    guard VTFrameRateConversionConfiguration.isSupported else {
        return BenchmarkRow(effect: "frameRateConversion", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "unsupported")
    }
    guard let config = VTFrameRateConversionConfiguration(
        frameWidth: width,
        frameHeight: height,
        usePrecomputedFlow: false,
        qualityPrioritization: quality,
        revision: VTFrameRateConversionConfiguration.defaultRevision
    ),
    let pixelFormat = preferredPixelFormat(from: config.supportedPixelFormats) else {
        return BenchmarkRow(effect: "frameRateConversion", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "config-failed")
    }

    let processor = VTFrameProcessor()
    do {
        try processor.startSession(configuration: config)
    } catch {
        return BenchmarkRow(effect: "frameRateConversion", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "session-failed")
    }
    defer { processor.endSession() }

    guard let destBuffer = allocatePixelBuffer(
        width: width,
        height: height,
        pixelFormat: pixelFormat,
        requiredAttributes: config.destinationPixelBufferAttributes
    ) else {
        return BenchmarkRow(effect: "frameRateConversion", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "alloc-failed")
    }

    var prevBuffer = renderRGhABuffer(
        width: width, height: height, frameIndex: 0,
        pixelFormat: pixelFormat, attributes: config.sourcePixelBufferAttributes
    )
    var timings: [Double] = []
    timings.reserveCapacity(measuredCount)
    let total = warmupCount + measuredCount

    for i in 0..<total {
        guard let prev = prevBuffer,
              let next = renderRGhABuffer(
                width: width, height: height, frameIndex: i + 1,
                pixelFormat: pixelFormat, attributes: config.sourcePixelBufferAttributes
              ) else {
            return BenchmarkRow(effect: "frameRateConversion", size: sizeLabel, quality: qualityLabel,
                                msPerFrame: nil, msPerMP: nil, basis: "input", note: "render-failed")
        }
        let t0 = CMTime(value: CMTimeValue(i * 2), timescale: 60)
        let tMid = CMTime(value: CMTimeValue(i * 2 + 1), timescale: 60)
        let t1 = CMTime(value: CMTimeValue((i + 1) * 2), timescale: 60)
        guard let prevFrame = VTFrameProcessorFrame(buffer: prev, presentationTimeStamp: t0),
              let nextFrame = VTFrameProcessorFrame(buffer: next, presentationTimeStamp: t1),
              let destFrame = VTFrameProcessorFrame(buffer: destBuffer, presentationTimeStamp: tMid),
              let params = VTFrameRateConversionParameters(
                sourceFrame: prevFrame,
                nextFrame: nextFrame,
                opticalFlow: nil,
                interpolationPhase: [0.5],
                submissionMode: i == 0 ? .random : .sequential,
                destinationFrames: [destFrame]
              ),
              let ms = runTimedProcess(processor: processor, parameters: params) else {
            return BenchmarkRow(effect: "frameRateConversion", size: sizeLabel, quality: qualityLabel,
                                msPerFrame: nil, msPerMP: nil, basis: "input", note: "process-failed")
        }
        if i >= warmupCount {
            timings.append(ms)
        }
        prevBuffer = next
    }

    let med = median(timings)
    let inputMP = Double(width * height) / 1_000_000.0
    return BenchmarkRow(
        effect: "frameRateConversion",
        size: sizeLabel,
        quality: qualityLabel,
        msPerFrame: med,
        msPerMP: med / inputMP,
        basis: "input",
        note: nil
    )
}

@available(macOS 15.4, *)
func benchmarkMotionBlur(
    width: Int,
    height: Int,
    quality: VTMotionBlurConfiguration.QualityPrioritization,
    qualityLabel: String
) -> BenchmarkRow {
    let sizeLabel = "\(width)x\(height)"
    guard VTMotionBlurConfiguration.isSupported else {
        return BenchmarkRow(effect: "motionBlur", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "unsupported")
    }
    guard let config = VTMotionBlurConfiguration(
        frameWidth: width,
        frameHeight: height,
        usePrecomputedFlow: false,
        qualityPrioritization: quality,
        revision: VTMotionBlurConfiguration.defaultRevision
    ),
    let pixelFormat = preferredPixelFormat(from: config.supportedPixelFormats) else {
        return BenchmarkRow(effect: "motionBlur", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "config-failed")
    }

    let processor = VTFrameProcessor()
    do {
        try processor.startSession(configuration: config)
    } catch {
        return BenchmarkRow(effect: "motionBlur", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "session-failed")
    }
    defer { processor.endSession() }

    guard let destBuffer = allocatePixelBuffer(
        width: width,
        height: height,
        pixelFormat: pixelFormat,
        requiredAttributes: config.destinationPixelBufferAttributes
    ) else {
        return BenchmarkRow(effect: "motionBlur", size: sizeLabel, quality: qualityLabel,
                            msPerFrame: nil, msPerMP: nil, basis: "input", note: "alloc-failed")
    }

    var prevBuffer = renderRGhABuffer(
        width: width, height: height, frameIndex: 0,
        pixelFormat: pixelFormat, attributes: config.sourcePixelBufferAttributes
    )
    var currBuffer = renderRGhABuffer(
        width: width, height: height, frameIndex: 1,
        pixelFormat: pixelFormat, attributes: config.sourcePixelBufferAttributes
    )
    var timings: [Double] = []
    timings.reserveCapacity(measuredCount)
    let total = warmupCount + measuredCount

    for i in 0..<total {
        guard let prev = prevBuffer,
              let curr = currBuffer,
              let next = renderRGhABuffer(
                width: width, height: height, frameIndex: i + 2,
                pixelFormat: pixelFormat, attributes: config.sourcePixelBufferAttributes
              ) else {
            return BenchmarkRow(effect: "motionBlur", size: sizeLabel, quality: qualityLabel,
                                msPerFrame: nil, msPerMP: nil, basis: "input", note: "render-failed")
        }
        let tPrev = CMTime(value: CMTimeValue(i), timescale: 30)
        let tCurr = CMTime(value: CMTimeValue(i + 1), timescale: 30)
        let tNext = CMTime(value: CMTimeValue(i + 2), timescale: 30)
        guard let prevFrame = VTFrameProcessorFrame(buffer: prev, presentationTimeStamp: tPrev),
              let currFrame = VTFrameProcessorFrame(buffer: curr, presentationTimeStamp: tCurr),
              let nextFrame = VTFrameProcessorFrame(buffer: next, presentationTimeStamp: tNext),
              let destFrame = VTFrameProcessorFrame(buffer: destBuffer, presentationTimeStamp: tCurr),
              let params = VTMotionBlurParameters(
                sourceFrame: currFrame,
                nextFrame: nextFrame,
                previousFrame: prevFrame,
                nextOpticalFlow: nil,
                previousOpticalFlow: nil,
                motionBlurStrength: 50,
                submissionMode: i == 0 ? .random : .sequential,
                destinationFrame: destFrame
              ),
              let ms = runTimedProcess(processor: processor, parameters: params) else {
            return BenchmarkRow(effect: "motionBlur", size: sizeLabel, quality: qualityLabel,
                                msPerFrame: nil, msPerMP: nil, basis: "input", note: "process-failed")
        }
        if i >= warmupCount {
            timings.append(ms)
        }
        prevBuffer = curr
        currBuffer = next
    }

    let med = median(timings)
    let inputMP = Double(width * height) / 1_000_000.0
    return BenchmarkRow(
        effect: "motionBlur",
        size: sizeLabel,
        quality: qualityLabel,
        msPerFrame: med,
        msPerMP: med / inputMP,
        basis: "input",
        note: nil
    )
}

@available(macOS 26.0, *)
func benchmarkTemporalNoise(width: Int, height: Int) -> (row: BenchmarkRow, stagingMedianMs: Double?, sourceFormat: String?) {
    let sizeLabel = "\(width)x\(height)"
    guard VTTemporalNoiseFilterConfiguration.isSupported else {
        return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                             msPerFrame: nil, msPerMP: nil, basis: "input", note: "unsupported"), nil, nil)
    }
    guard let sourcePixelFormat = VTTemporalNoiseFilterConfiguration.supportedSourcePixelFormats.first(where: { candidate in
        uncompressedStagingFormat(for: candidate) != nil
            || candidate == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || candidate == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || candidate == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || candidate == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }) else {
        return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                             msPerFrame: nil, msPerMP: nil, basis: "input", note: "no-format"), nil, nil)
    }
    let fmtName = fourCC(sourcePixelFormat)

    guard let config = VTTemporalNoiseFilterConfiguration(
        frameWidth: width,
        frameHeight: height,
        sourcePixelFormat: sourcePixelFormat
    ) else {
        return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                             msPerFrame: nil, msPerMP: nil, basis: "input", note: "config-failed"), nil, fmtName)
    }

    let processor = VTFrameProcessor()
    do {
        try processor.startSession(configuration: config)
    } catch {
        return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                             msPerFrame: nil, msPerMP: nil, basis: "input", note: "session-failed"), nil, fmtName)
    }
    defer { processor.endSession() }

    var transferSession: VTPixelTransferSession?
    if uncompressedStagingFormat(for: sourcePixelFormat) != nil {
        guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transferSession) == noErr else {
            return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                                 msPerFrame: nil, msPerMP: nil, basis: "input", note: "transfer-failed"), nil, fmtName)
        }
    }
    defer {
        if let transferSession { VTPixelTransferSessionInvalidate(transferSession) }
    }

    let destAttrs = config.destinationPixelBufferAttributes
    let destSpec = bufferSpec(
        from: destAttrs,
        fallbackWidth: width,
        fallbackHeight: height,
        fallbackFormat: sourcePixelFormat
    )
    guard let destBuffer = allocatePixelBuffer(
        width: destSpec.width,
        height: destSpec.height,
        pixelFormat: destSpec.pixelFormat,
        requiredAttributes: destAttrs
    ) else {
        return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                             msPerFrame: nil, msPerMP: nil, basis: "input", note: "alloc-failed"), nil, fmtName)
    }
    attachRec709ColorMetadata(to: destBuffer)

    let usePrev = (config.previousFrameCount ?? 1) > 0
    let useNext = (config.nextFrameCount ?? 1) > 0

    var prevEntry = renderTNFBuffer(
        width: width, height: height, frameIndex: 0,
        pixelFormat: sourcePixelFormat, attributes: config.sourcePixelBufferAttributes,
        transferSession: transferSession
    )
    var currEntry = renderTNFBuffer(
        width: width, height: height, frameIndex: 1,
        pixelFormat: sourcePixelFormat, attributes: config.sourcePixelBufferAttributes,
        transferSession: transferSession
    )

    var timings: [Double] = []
    var stagingTimings: [Double] = []
    timings.reserveCapacity(measuredCount)
    stagingTimings.reserveCapacity(measuredCount)
    let total = warmupCount + measuredCount

    for i in 0..<total {
        guard let prev = prevEntry,
              let curr = currEntry,
              let next = renderTNFBuffer(
                width: width, height: height, frameIndex: i + 2,
                pixelFormat: sourcePixelFormat, attributes: config.sourcePixelBufferAttributes,
                transferSession: transferSession
              ) else {
            return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                                 msPerFrame: nil, msPerMP: nil, basis: "input", note: "render-failed"), nil, fmtName)
        }
        let tPrev = CMTime(value: CMTimeValue(i), timescale: 30)
        let tCurr = CMTime(value: CMTimeValue(i + 1), timescale: 30)
        let tNext = CMTime(value: CMTimeValue(i + 2), timescale: 30)
        guard let prevFrame = VTFrameProcessorFrame(buffer: prev.buffer, presentationTimeStamp: tPrev),
              let currFrame = VTFrameProcessorFrame(buffer: curr.buffer, presentationTimeStamp: tCurr),
              let nextFrame = VTFrameProcessorFrame(buffer: next.buffer, presentationTimeStamp: tNext),
              let destFrame = VTFrameProcessorFrame(buffer: destBuffer, presentationTimeStamp: tCurr),
              let params = VTTemporalNoiseFilterParameters(
                sourceFrame: currFrame,
                nextFrames: useNext ? [nextFrame] : [],
                previousFrames: usePrev ? [prevFrame] : [],
                destinationFrame: destFrame,
                filterStrength: 0.5,
                hasDiscontinuity: i == 0
              ),
              let ms = runTimedProcess(processor: processor, parameters: params) else {
            return (BenchmarkRow(effect: "temporalDenoise", size: sizeLabel, quality: "default",
                                 msPerFrame: nil, msPerMP: nil, basis: "input", note: "process-failed"), nil, fmtName)
        }
        if i >= warmupCount {
            timings.append(ms)
            stagingTimings.append(next.stagingMs)
        }
        prevEntry = curr
        currEntry = next
    }

    let med = median(timings)
    let inputMP = Double(width * height) / 1_000_000.0
    return (
        BenchmarkRow(
            effect: "temporalDenoise",
            size: sizeLabel,
            quality: "default",
            msPerFrame: med,
            msPerMP: med / inputMP,
            basis: "input",
            note: nil
        ),
        median(stagingTimings),
        fmtName
    )
}

@available(macOS 26.0, *)
func benchmarkSuperResolution(inputWidth: Int, inputHeight: Int) -> BenchmarkRow {
    let scaleFactor = VTSuperResolutionScalerConfiguration.supportedScaleFactors.first ?? 4
    let outW = inputWidth * scaleFactor
    let outH = inputHeight * scaleFactor
    let sizeLabel = "\(inputWidth)x\(inputHeight)->\(outW)x\(outH)"
    guard VTSuperResolutionScalerConfiguration.isSupported else {
        return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                            msPerFrame: nil, msPerMP: nil, basis: "output", note: "unsupported")
    }
    guard let config = VTSuperResolutionScalerConfiguration(
        frameWidth: inputWidth,
        frameHeight: inputHeight,
        scaleFactor: scaleFactor,
        inputType: .video,
        usePrecomputedFlow: false,
        qualityPrioritization: .normal,
        revision: VTSuperResolutionScalerConfiguration.defaultRevision
    ) else {
        return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                            msPerFrame: nil, msPerMP: nil, basis: "output", note: "config-failed")
    }
    guard config.configurationModelStatus == .ready else {
        return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                            msPerFrame: nil, msPerMP: nil, basis: "output", note: "asset-not-ready")
    }
    guard let pixelFormat = preferredPixelFormat(from: config.supportedPixelFormats) else {
        return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                            msPerFrame: nil, msPerMP: nil, basis: "output", note: "no-format")
    }

    let processor = VTFrameProcessor()
    do {
        try processor.startSession(configuration: config)
    } catch {
        return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                            msPerFrame: nil, msPerMP: nil, basis: "output", note: "session-failed")
    }
    defer { processor.endSession() }

    let destAttrs = config.destinationPixelBufferAttributes
    let destSpec = bufferSpec(
        from: destAttrs,
        fallbackWidth: outW,
        fallbackHeight: outH,
        fallbackFormat: pixelFormat
    )
    // Two alternating destination buffers so previousOutputFrame never aliases destinationFrame.
    guard let destBufA = allocatePixelBuffer(
        width: destSpec.width,
        height: destSpec.height,
        pixelFormat: destSpec.pixelFormat,
        requiredAttributes: destAttrs
    ),
    let destBufB = allocatePixelBuffer(
        width: destSpec.width,
        height: destSpec.height,
        pixelFormat: destSpec.pixelFormat,
        requiredAttributes: destAttrs
    ) else {
        return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                            msPerFrame: nil, msPerMP: nil, basis: "output", note: "alloc-failed")
    }

    var prevInputFrame: VTFrameProcessorFrame?
    var prevOutputFrame: VTFrameProcessorFrame?
    var timings: [Double] = []
    timings.reserveCapacity(measuredCount)
    let total = warmupCount + measuredCount

    for i in 0..<total {
        guard let inputBuf = renderRGhABuffer(
            width: inputWidth, height: inputHeight, frameIndex: i,
            pixelFormat: pixelFormat, attributes: config.sourcePixelBufferAttributes
        ) else {
            return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                                msPerFrame: nil, msPerMP: nil, basis: "output", note: "render-failed")
        }
        let destBuf = (i % 2 == 0) ? destBufA : destBufB
        let pts = CMTime(value: CMTimeValue(i), timescale: 30)
        guard let currFrame = VTFrameProcessorFrame(buffer: inputBuf, presentationTimeStamp: pts),
              let destFrame = VTFrameProcessorFrame(buffer: destBuf, presentationTimeStamp: pts) else {
            return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                                msPerFrame: nil, msPerMP: nil, basis: "output", note: "frame-failed")
        }
        let useSequential = i > 0 && prevInputFrame != nil && prevOutputFrame != nil
        guard let params = VTSuperResolutionScalerParameters(
            sourceFrame: currFrame,
            previousFrame: useSequential ? prevInputFrame : nil,
            previousOutputFrame: useSequential ? prevOutputFrame : nil,
            opticalFlow: nil,
            submissionMode: useSequential ? .sequential : .random,
            destinationFrame: destFrame
        ),
        let ms = runTimedProcess(processor: processor, parameters: params) else {
            return BenchmarkRow(effect: "superResolution", size: sizeLabel, quality: "video/normal",
                                msPerFrame: nil, msPerMP: nil, basis: "output", note: "process-failed")
        }
        if i >= warmupCount {
            timings.append(ms)
        }
        prevInputFrame = currFrame
        prevOutputFrame = destFrame
    }

    let med = median(timings)
    let outputMP = Double(destSpec.width * destSpec.height) / 1_000_000.0
    return BenchmarkRow(
        effect: "superResolution",
        size: "\(inputWidth)x\(inputHeight)->\(destSpec.width)x\(destSpec.height)",
        quality: "video/normal",
        msPerFrame: med,
        msPerMP: med / outputMP,
        basis: "output",
        note: nil
    )
}

func pad(_ text: String, _ width: Int, rightAlign: Bool = false) -> String {
    if text.count >= width { return text }
    let padding = String(repeating: " ", count: width - text.count)
    return rightAlign ? (padding + text) : (text + padding)
}

print("Lutty FrameFX Benchmark")
print("Chip: \(chipName())")
print("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
print("Samples: \(warmupCount) warmup + \(measuredCount) steady-state measured frames (median reported)")
print("Timing scope: VTFrameProcessor.process + completion wait (matches VTFrameProcessorPipeline.runProcess)")
print("")

var rows: [BenchmarkRow] = []
var tnfNotes: [String] = []

if #available(macOS 15.4, *) {
    rows.append(benchmarkFRC(width: 1280, height: 720, quality: .normal, qualityLabel: "normal"))
    rows.append(benchmarkFRC(width: 1280, height: 720, quality: .quality, qualityLabel: "quality"))
    rows.append(benchmarkFRC(width: 1920, height: 1080, quality: .normal, qualityLabel: "normal"))
    rows.append(benchmarkFRC(width: 1920, height: 1080, quality: .quality, qualityLabel: "quality"))

    rows.append(benchmarkMotionBlur(width: 1280, height: 720, quality: .normal, qualityLabel: "normal"))
    rows.append(benchmarkMotionBlur(width: 1280, height: 720, quality: .quality, qualityLabel: "quality"))
    rows.append(benchmarkMotionBlur(width: 1920, height: 1080, quality: .normal, qualityLabel: "normal"))
    rows.append(benchmarkMotionBlur(width: 1920, height: 1080, quality: .quality, qualityLabel: "quality"))
} else {
    print("macOS 15.4+ required for FRC and MotionBlur.")
}

if #available(macOS 26.0, *) {
    for (w, h) in [(1280, 720), (1920, 1080)] {
        let res = benchmarkTemporalNoise(width: w, height: h)
        rows.append(res.row)
        if let stageMs = res.stagingMedianMs, let fmt = res.sourceFormat {
            let mp = Double(w * h) / 1_000_000.0
            tnfNotes.append(String(format: "TNF %dx%d source=%@: 420v staging+VTPixelTransfer=%.2f ms/frame (%.2f ms/MP, outside process timer)",
                                   w, h, fmt, stageMs, stageMs / mp))
        }
    }
    rows.append(benchmarkSuperResolution(inputWidth: 320, inputHeight: 180))
    rows.append(benchmarkSuperResolution(inputWidth: 640, inputHeight: 360))
    rows.append(benchmarkSuperResolution(inputWidth: 960, inputHeight: 540))
} else {
    print("macOS 26.0+ required for TemporalNoise and SuperResolution.")
}

let header = "\(pad("effect", 20))  \(pad("size", 21))  \(pad("quality", 12))  \(pad("ms/frame", 10, rightAlign: true))  \(pad("ms/MP", 8, rightAlign: true))  \(pad("basis", 6))"
print(header)
print(String(repeating: "-", count: header.count))
for row in rows {
    let msFrameStr = row.msPerFrame.map { String(format: "%.2f", $0) } ?? (row.note ?? "n/a")
    let msMPStr = row.msPerMP.map { String(format: "%.2f", $0) } ?? "-"
    print("\(pad(row.effect, 20))  \(pad(row.size, 21))  \(pad(row.quality, 12))  \(pad(msFrameStr, 10, rightAlign: true))  \(pad(msMPStr, 8, rightAlign: true))  \(pad(row.basis, 6))")
}

if !tnfNotes.isEmpty {
    print("")
    for note in tnfNotes {
        print(note)
    }
}

print("")
print("Derived calibration summary:")
if let frc1080Normal = rows.first(where: { $0.effect == "frameRateConversion" && $0.size == "1920x1080" && $0.quality == "normal" })?.msPerMP {
    print(String(format: "  frameRateConversionMsPerMP (1080p normal): %.2f", frc1080Normal))
    if let frc1080Quality = rows.first(where: { $0.effect == "frameRateConversion" && $0.size == "1920x1080" && $0.quality == "quality" })?.msPerMP {
        let ratio = frc1080Quality / frc1080Normal
        let clamped = min(3.0, max(1.0, ratio))
        print(String(format: "  FRC 1080p quality/normal ratio: %.3f (clamped 1.0...3.0 -> %.2f)", ratio, clamped))
    }
}
if let mb1080Normal = rows.first(where: { $0.effect == "motionBlur" && $0.size == "1920x1080" && $0.quality == "normal" })?.msPerMP {
    print(String(format: "  motionBlurMsPerMP (1080p normal):          %.2f", mb1080Normal))
    if let mb1080Quality = rows.first(where: { $0.effect == "motionBlur" && $0.size == "1920x1080" && $0.quality == "quality" })?.msPerMP {
        print(String(format: "  MB 1080p quality/normal ratio:             %.3f", mb1080Quality / mb1080Normal))
    }
}
if let tnf1080 = rows.first(where: { $0.effect == "temporalDenoise" && $0.size == "1920x1080" })?.msPerMP {
    print(String(format: "  temporalNoiseMsPerMP (1080p):              %.2f", tnf1080))
}
let srRates = rows.filter { $0.effect == "superResolution" }.compactMap(\.msPerMP)
if !srRates.isEmpty {
    print(String(format: "  superResolutionMsPerOutputMP (median):     %.2f", median(srRates)))
}
