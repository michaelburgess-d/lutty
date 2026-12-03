import AVFoundation
import CoreImage
import CoreVideo
import Foundation

public extension GradeEngine {
    static var videoPixelSettings: [String: NSNumber] {
        [kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_420YpCbCr10BiPlanarFullRange),
         kCVPixelBufferMetalCompatibilityKey as String: NSNumber(value: true)]
    }

    func videoFrame(_ pixels: CVPixelBuffer, orientation: CGAffineTransform, input: InputProfile) -> CIImage {
        // Decode Rec.709 and Sony log into the same numeric working space. The Sony cube
        // interprets the log RGB codes before any display transfer conversion.
        let transfer = CVBufferCopyAttachment(pixels, kCVImageBufferTransferFunctionKey, nil)
        let isRec709 = (transfer as? String) == (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        let options: [CIImageOption: Any] = input.isLog || isRec709 ? [.colorSpace: Self.rec709] : [:]
        return CIImage(cvPixelBuffer: pixels, options: options).transformed(by: orientation)
    }

    func firstVideoFrame(from url: URL, input: InputProfile) async throws -> CIImage {
        try await videoFrame(from: url, at: 0, input: input).image
    }

    func videoFrame(from url: URL, at seconds: Double, input: InputProfile) async throws
        -> (image: CIImage, time: Double) {
        let asset = try await AVURLAsset(url: MediaFormats.prepareVideo(url))
        let (reader, output, track) = try await videoReader(asset)
        let orientation = try await track.load(.preferredTransform)
        if seconds > 0 {
            let time = CMTime(seconds: seconds, preferredTimescale: 60_000)
            reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        }
        guard reader.startReading(),
              let sample = output.copyNextSampleBuffer(),
              let pixels = sample.imageBuffer else {
            throw reader.error ?? LuttyError.message("Could not decode the first video frame.")
        }
        reader.cancelReading()
        return (videoFrame(pixels, orientation: orientation, input: input), sample.presentationTimeStamp.seconds)
    }

    static func videoInfo(_ url: URL) async throws -> (duration: Double, fps: Double) {
        let asset = try await AVURLAsset(url: MediaFormats.prepareVideo(url))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration).seconds
        let fps = try await track.load(.nominalFrameRate)
        guard duration.isFinite && duration > 0 else { throw LuttyError.message("Video duration is unavailable.") }
        return (duration, fps > 0 ? Double(fps) : 30)
    }

    func exportVideo(from source: URL, with grade: Grade, to destination: URL,
                     maximumDuration: Double = 3) async throws {
        let asset = try await AVURLAsset(url: MediaFormats.prepareVideo(source))
        let (reader, output, track) = try await videoReader(asset)
        let orientation = try await track.load(.preferredTransform)
        let naturalSize = try await track.load(.naturalSize)
        let orientedBounds = CGRect(origin: .zero, size: naturalSize).applying(orientation)
        let crop = grade.cropBounds(in: orientedBounds)
        let ratio = min(1, 1920 / crop.width, 1080 / crop.height)
        let width = Int(crop.width * ratio) / 2 * 2
        let height = Int(crop.height * ratio) / 2 * 2
        guard width > 0, height > 0 else { throw LuttyError.message("Video dimensions are too small.") }

        let staging = destination.deletingLastPathComponent()
            .appending(path: ".lutty-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        let writer = try AVAssetWriter(outputURL: staging, fileType: .mp4)
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        guard writer.canAdd(writerInput) else { throw LuttyError.message("Could not set up H.264 encoding.") }
        writer.add(writerInput)
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? LuttyError.message("Could not start video export.")
        }
        writer.startSession(atSourceTime: .zero)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        var start: CMTime?
        while let sample = output.copyNextSampleBuffer(), let pixels = sample.imageBuffer {
            try Task.checkCancellation()
            let pts = sample.presentationTimeStamp
            if start == nil { start = pts }
            let time = pts - (start ?? pts)
            if time.seconds >= maximumDuration { break }
            while !writerInput.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw writer.error ?? LuttyError.message("The video encoder stopped.")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buffer else { throw LuttyError.message("Could not allocate an export frame.") }
            let image = videoFrame(pixels, orientation: orientation, input: grade.input)
            let result = render(image, with: grade, at: time.seconds)
            let scaled = result.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / result.extent.width,
                                                                  y: CGFloat(height) / result.extent.height))
            context.render(scaled, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           colorSpace: Self.rec709)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? LuttyError.message("Could not write a video frame.")
            }
        }
        if let error = reader.error { throw error }
        guard start != nil else { throw LuttyError.message("No video frames were decoded.") }
        writerInput.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Video export did not finish.")
        }
        try FileManager.default.moveItem(at: staging, to: destination)
    }

    private func videoReader(_ asset: AVURLAsset) async throws
        -> (AVAssetReader, AVAssetReaderTrackOutput, AVAssetTrack) {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: Self.videoPixelSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(output)
        return (reader, output, track)
    }
}
