// Writes a 64x36, ten-frame ProRes 422 QuickTime clip for the CLI acceptance scenarios. With "tagged", Apple Log
// is set the way a camera pipeline sets it: on the source pixel buffers, which the encoder carries into the
// track's format description. QuickTime keeps the tag; MPEG-4 drops it, so the output must be a .mov.
// It imports only AVFoundation, so it runs without a SwiftPM build (the same writer as
// `CameraLogDefaultsTests.writeClip`):
//
//   swiftc -parse-as-library Scripts/make-apple-log-clip.swift -o /tmp/make-apple-log-clip
//   /tmp/make-apple-log-clip OUTPUT.mov tagged|plain
import AVFoundation

@main struct MakeAppleLogClip {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, ["tagged", "plain"].contains(arguments[2]),
              arguments[1].lowercased().hasSuffix(".mov") else {
            FileHandle.standardError.write(Data("usage: make-apple-log-clip OUTPUT.mov tagged|plain\n".utf8))
            exit(2)
        }
        let url = URL(fileURLWithPath: arguments[1])
        let tagged = arguments[2] == "tagged"
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 64, AVVideoHeightKey: 36,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<10 {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    writer.cancelWriting()
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            var created: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
            guard let buffer = created else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            // A mid-grey log-like signal, so Apple Log and Display render visibly differently.
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0x60, CVPixelBufferGetDataSize(buffer)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if tagged {
                CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey,
                                      kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                      kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                      kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                      kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10)) else {
                writer.cancelWriting()
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first else { throw CocoaError(.fileReadCorruptFile) }
        let log = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_LogTransferFunction)
        guard (log as? String == (kCMFormatDescriptionLogTransferFunction_AppleLog as String)) == tagged else {
            FileHandle.standardError.write(Data("The written clip's Apple Log tag does not match the request.\n".utf8))
            exit(1)
        }
        print("\(url.lastPathComponent) log=\(log.map { "\($0)" } ?? "none")")
    }
}
