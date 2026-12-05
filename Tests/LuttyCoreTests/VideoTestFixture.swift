import AVFoundation
import Foundation
@testable import LuttyCore

/// Writes a small H.264 clip with exact frame timestamps and known RGB input values.
func writeTestVideo(
    to url: URL,
    width: Int = 64,
    height: Int = 36,
    frameRate: FrameRate = .rate30,
    frameCount: Int = 30,
    transform: CGAffineTransform = .identity,
    colorForFrame: @Sendable (Int) -> (UInt8, UInt8, UInt8) = { _ in (255, 255, 255) },
    colorForPixel: (@Sendable (Int, Int, Int) -> (UInt8, UInt8, UInt8))? = nil
) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 4_000_000,
            AVVideoExpectedSourceFrameRateKey: frameRate.value,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    input.mediaTimeScale = CMTimeScale(frameRate.numerator)
    input.transform = transform
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
    )
    writer.add(input)
    guard writer.startWriting() else {
        throw writer.error ?? LuttyError.message("Failed to start synthetic video writer.")
    }
    writer.startSession(atSourceTime: .zero)
    defer {
        if writer.status == .writing { writer.cancelWriting() }
    }

    for index in 0..<frameCount {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .seconds(5)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Synthetic writer stopped before all frames were appended.")
            }
            guard ContinuousClock.now < deadline else {
                throw LuttyError.message("Synthetic video writer stalled at frame \(index).")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw LuttyError.message("Failed to allocate pixel buffer.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let frameColor = colorForFrame(index)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = ptr.advanced(by: y * bytesPerRow)
                for x in 0..<width {
                    let (r, g, b) = colorForPixel?(index, x, y) ?? frameColor
                    row[x * 4 + 0] = b
                    row[x * 4 + 1] = g
                    row[x * 4 + 2] = r
                    row[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let pts = CMTime(value: Int64(index) * Int64(frameRate.denominator), timescale: CMTimeScale(frameRate.numerator))
        guard adaptor.append(buffer, withPresentationTime: pts) else {
            throw writer.error ?? LuttyError.message("Failed to append frame \(index).")
        }
    }

    writer.endSession(atSourceTime: CMTime(value: Int64(frameCount) * Int64(frameRate.denominator),
                                           timescale: CMTimeScale(frameRate.numerator)))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else {
        throw writer.error ?? LuttyError.message("Synthetic video writer did not finish.")
    }
}
