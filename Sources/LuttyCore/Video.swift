import AVFoundation
import CoreImage
import CoreVideo
import Darwin
import Foundation

public extension GradeEngine {
    /// Legacy settings for callers without a source track. Use the track overload for decoding.
    static var videoPixelSettings: [String: NSNumber] {
        videoPixelSettings(fullRange: true)
    }

    static func videoPixelSettings(fullRange: Bool, pixelFormat422: Bool = false) -> [String: NSNumber] {
        let format: OSType = if pixelFormat422 {
            fullRange ? kCVPixelFormatType_422YpCbCr10BiPlanarFullRange : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        } else {
            fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return [kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: format),
                kCVPixelBufferMetalCompatibilityKey as String: NSNumber(value: true)]
    }

    static func isFullRangeVideo(_ track: AVAssetTrack) async throws -> Bool {
        isFullRangeVideo(try await track.load(.formatDescriptions))
    }

    private static func isFullRangeVideo(_ descriptions: [CMFormatDescription]) -> Bool {
        descriptions.contains { format in
            (CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? NSNumber)?.boolValue == true
        }
    }

    static func videoPixelSettings(for descriptions: [CMFormatDescription], pixelFormat422: Bool = false) -> [String: NSNumber] {
        videoPixelSettings(fullRange: isFullRangeVideo(descriptions), pixelFormat422: pixelFormat422)
    }

    static func videoPixelSettings(for track: AVAssetTrack, pixelFormat422: Bool = false) async throws -> [String: NSNumber] {
        videoPixelSettings(for: try await track.load(.formatDescriptions), pixelFormat422: pixelFormat422)
    }

    static func videoPixelSettings(for asset: AVAsset, pixelFormat422: Bool = false) async throws -> [String: NSNumber] {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            return videoPixelSettings(fullRange: false, pixelFormat422: pixelFormat422)
        }
        return try await videoPixelSettings(for: track, pixelFormat422: pixelFormat422)
    }

    /// True when `videoFrame` applies the HLG or PQ input transform to this buffer.
    /// Only these frames have a highlight shoulder for HDR output to invert.
    static func receivesHDRInputTransform(_ pixels: CVPixelBuffer, input: InputProfile) -> Bool {
        VideoDecode.effectiveTransfer(pixels, input: input)?.isHDR == true
    }

    /// `orientation` is a Core Image transform, such as `VideoFrameGeometry.orientation`, and never a
    /// track's raw `preferredTransform`.
    package func videoFrame(_ pixels: CVPixelBuffer, orientation: CGAffineTransform, input: InputProfile) -> CIImage {
        var image: CIImage
        if let transfer = VideoDecode.effectiveTransfer(pixels, input: input) {
            let primaries = CVBufferCopyAttachment(pixels, kCVImageBufferColorPrimariesKey, nil) as? String
            if transfer.isHDR {
                // Use Core Image's YCbCr conversion with the source matrix attachment, and assign our
                // working colour space to pass the resulting R'G'B' signal to the BT.2100 transform.
                // Without a matrix attachment the chroma conversion is Core Image's default.
                let signal = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: Self.rec709])
                image = HDRTransform.working(fromSignal: signal, transfer: transfer,
                                             primaries: HDRPrimaries(attachment: primaries))
            } else if transfer == .colorMatched {
                // sRGB and linear transfers go through Core Image colour matching.
                image = CIImage(cvPixelBuffer: pixels)
            } else {
                // Treat 709, 601, xvYCC (iec61966-2-4), BT.2020-10/12 and unknown transfers as
                // 709-encoded while honouring the source primaries tag.
                image = VideoDecode.rec709EncodedImage(pixels, primaries: primaries, workingSpace: Self.rec709)
            }
        } else {
            // Decode camera log directly into the working numeric space without display
            // colour matching so log kernels and technical LUTs receive raw signal values.
            image = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: Self.rec709])
            // S-Log3 is defined on camera code / 1023. Apple Log uses the normalized video signal,
            // which is what Core Image already delivers for either range.
            if input.usesSonyCodeValues,
               let range = VideoDecode.videoRangeScaleOffset(for: CVPixelBufferGetPixelFormatType(pixels)) {
                image = VideoDecode.applyRangeAffine(image, scale: range.scale, offset: range.offset)
            }
        }
        return image.transformed(by: orientation)
    }

    func firstVideoFrame(from url: URL, input: InputProfile) async throws -> CIImage {
        try await videoFrame(from: url, at: 0, input: input).image
    }

    func videoFrame(from url: URL, at seconds: Double, input: InputProfile) async throws
        -> (image: CIImage, time: Double) {
        let frame = try await videoFrameWithHDR(from: url, at: seconds, input: input)
        return (frame.image, frame.time)
    }

    package func videoFrameWithHDR(from url: URL, at seconds: Double, input: InputProfile) async throws
        -> (image: CIImage, time: Double, hasHDRTransfer: Bool) {
        let asset = try await MediaFormats.prepareVideoAsset(url)
        return try await videoFrameWithHDR(from: asset, at: seconds, input: input)
    }

    func videoFrame(from asset: AVURLAsset, at seconds: Double, input: InputProfile) async throws
        -> (image: CIImage, time: Double) {
        let frame = try await videoFrameWithHDR(from: asset, at: seconds, input: input)
        return (frame.image, frame.time)
    }

    package func videoFrameWithHDR(from asset: AVURLAsset, at seconds: Double, input: InputProfile) async throws
        -> (image: CIImage, time: Double, hasHDRTransfer: Bool) {
        try await videoFrame(asset, at: seconds, input: input, on: MediaReaderQueue("video.frame"))
    }

    private func videoFrame(_ asset: AVURLAsset, at seconds: Double, input: InputProfile,
                            on queue: isolated MediaReaderQueue) async throws
        -> (image: CIImage, time: Double, hasHDRTransfer: Bool) {
        let (reader, output, track) = try await videoReader(asset, on: queue)
        let (naturalSize, orientation, descriptions) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let hasHDRTransfer = VideoTransfer.of(descriptions).isHDR
        let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: orientation)
        if seconds > 0 {
            let time = CMTime(seconds: seconds, preferredTimescale: 60_000)
            reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        }
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start video decoding.")
        }
        let samples = VideoSampleReader(reader: reader, output: output)
        defer { samples.stop() }
        guard let sample = try await samples.next()?.value, let pixels = sample.imageBuffer else {
            throw LuttyError.message("Could not decode the first video frame.")
        }
        return (geometry.present(pixels, using: self, input: input), sample.presentationTimeStamp.seconds, hasHDRTransfer)
    }

    static func videoInfo(_ url: URL) async throws -> (duration: Double, fps: Double) {
        try await videoInfo(MediaFormats.prepareVideoAsset(url))
    }

    static func videoInfo(_ asset: AVURLAsset) async throws -> (duration: Double, fps: Double) {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration).seconds
        let fps = try await track.load(.nominalFrameRate)
        guard duration.isFinite && duration > 0 else { throw LuttyError.message("Video duration is unavailable.") }
        return (duration, fps > 0 ? Double(fps) : 30)
    }

    /// The full source duration with precise timing, for edits in source sample coordinates.
    static func videoDuration(_ url: URL) async throws -> CMTime {
        let asset = try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration)
        guard TimelineTimeMath.isTimelineTime(duration), duration > .zero else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        return duration
    }

    /// Source-time span that carries picture frames, accounting for late-starting video tracks
    /// (such as audio starting before video or an initial empty edit segment).
    package static func videoPictureTimeRange(_ url: URL) async -> MaskTrackRange? {
        guard let asset = try? await MediaFormats.prepareVideoAsset(url, preciseTiming: true) else { return nil }
        return await videoPictureTimeRange(asset)
    }

    package static func videoPictureTimeRange(_ asset: AVURLAsset) async -> MaskTrackRange? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return nil }
        guard let (duration, trackRange, segments) = try? await (
            asset.load(.duration),
            track.load(.timeRange),
            track.load(.segments)
        ) else { return nil }
        let clipDuration = duration.isNumeric ? max(0, duration.seconds) : 0
        guard clipDuration > 0 else { return nil }
        let nonEmpty = segments.filter {
            !$0.isEmpty && $0.timeMapping.target.start.isNumeric && $0.timeMapping.target.end.isNumeric
        }
        let start = nonEmpty.first.map { max(0, $0.timeMapping.target.start.seconds) }
            ?? (trackRange.start.isNumeric ? max(0, trackRange.start.seconds) : 0)
        let rawEnd = nonEmpty.last.map { max(start, $0.timeMapping.target.end.seconds) }
            ?? (trackRange.end.isNumeric ? max(start, trackRange.end.seconds) : clipDuration)
        let end = min(clipDuration, max(start, rawEnd))
        return MaskTrackRange(start: start, end: end)
    }

    func exportVideo(from source: URL, with grade: Grade, to destination: URL,
                     maximumDuration: Double = 3) async throws {
        _ = try await exportVideoVerified(from: source, with: grade, to: destination, maximumDuration: maximumDuration)
    }

    package func exportVideoVerified(from source: URL, with grade: Grade, to destination: URL,
                                     maximumDuration: Double = 3,
                                     onActivity: (@Sendable (String) -> Void)? = nil) async throws -> UnifyFileIdentity {
        onActivity?("preparing")
        try grade.timeline.requireUnretimedPlayback()
        var exportGrade = grade
        if !exportGrade.audio.removed, !exportGrade.audio.voiceReplacements.isEmpty {
            try await VoiceReplacementMixer.validate(
                exportGrade.audio.voiceReplacements, forClip: source,
                timeline: exportGrade.timeline, audioRemoved: exportGrade.audio.removed
            )
        }
        let replacementSession = try await PictureReplacementRenderer.openForExport(of: exportGrade, clipURL: source)
        defer { replacementSession?.close() }
        exportGrade.pictureReplacementSession = replacementSession
        if DepthResolver.gradeRequiresDepth(exportGrade) {
            let depthResolver = DepthResolver.override ?? .live
            let duration = (try? await Self.videoInfo(source).duration) ?? exportGrade.depthMap?.sourceDuration?.seconds ?? maximumDuration
            let targetEnd = max(0, min(duration, maximumDuration) - 0.05)
            let covered: Bool = if let track = exportGrade.depthMap?.track {
                targetEnd <= 0 ? track.covers(sourceSeconds: 0) : track.covers(rangeStart: 0, rangeEnd: targetEnd)
            } else {
                false
            }
            if !covered {
                onActivity?("depth analysis")
                let report = try await depthResolver.analyze(
                    source: source,
                    grade: exportGrade,
                    scope: .clip,
                    sourceTime: nil,
                    maximumSourceSeconds: maximumDuration,
                    onProgress: { _ in onActivity?("depth analysis") }
                )
                exportGrade.depthMap = report.map
                let maskResolver = SmartMaskResolver.override ?? .live
                exportGrade = try await maskResolver.resolve(exportGrade, source: source)
            }
        }
        let asset = try await MediaFormats.prepareVideoAsset(source)
        return try await exportVideo(asset, with: exportGrade, to: destination, maximumDuration: maximumDuration,
                                     onActivity: onActivity, on: MediaReaderQueue("video.export"))
    }

    private func exportVideo(_ asset: AVURLAsset, with grade: Grade, to destination: URL,
                             maximumDuration: Double, onActivity: (@Sendable (String) -> Void)? = nil,
                             on queue: isolated MediaReaderQueue) async throws
        -> UnifyFileIdentity {
        let (reader, output, track) = try await videoReader(asset, on: queue)
        let orientation = try await track.load(.preferredTransform)
        let naturalSize = try await track.load(.naturalSize)
        let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: orientation)
        let crop = grade.cropBounds(in: geometry.bounds)
        let ratio = min(1, 1920 / crop.width, 1080 / crop.height)
        let width = Int(crop.width * ratio) / 2 * 2
        let height = Int(crop.height * ratio) / 2 * 2
        guard width > 0, height > 0 else { throw LuttyError.message("Video dimensions are too small.") }

        try Task.checkCancellation()
        let folder = try ExportStaging(beside: destination)
        defer { folder.finish() }
        let staging = folder.url.appending(path: "output.mp4")
        let writer = try AVAssetWriter(outputURL: staging, fileType: .mp4)
        writer.directoryForTemporaryFiles = folder.url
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
        try folder.requireUnused(staging)
        let beforeStart = try folder.writerEntries()
        let samples = VideoSampleReader(reader: reader, output: output)
        defer { samples.stop() }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? LuttyError.message("Could not start video export.")
        }
        try folder.recordMovie(staging, since: beforeStart)
        writer.startSession(atSourceTime: .zero)
        onActivity?("video encoding")
        var start: CMTime?
        var frameIndex = 0
        while let sample = try await samples.next()?.value, let pixels = sample.imageBuffer {
            try Task.checkCancellation()
            onActivity?("video encoding")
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
            let image = geometry.present(pixels, using: self, input: grade.input)
            let sourceIsHDR = Self.receivesHDRInputTransform(pixels, input: grade.input)
            let result = render(image, with: grade, at: time.seconds, sourceTime: pts, sourceIsHDR: sourceIsHDR)
            try grade.pictureReplacementSession?.checkFailure()
            // Same Lanczos minification and 8-bit dither as the production video path.
            let scaled = ProductionExport.resample(result, to: CGSize(width: width, height: height))
            let quantized = ExportDither.apply8Bit(scaled, in: Self.rec709, seed: frameIndex)
            frameIndex += 1
            context.render(quantized, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           colorSpace: Self.rec709)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? LuttyError.message("Could not write a video frame.")
            }
        }
        guard start != nil else { throw LuttyError.message("No video frames were decoded.") }
        try Task.checkCancellation()
        guard folder.holdsRecordedFile(staging) else { throw ExportPublication.error(ESTALE, at: staging) }
        writerInput.markAsFinished()
        onActivity?("finalising")
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Video export did not finish.")
        }
        let encoded = try folder.verifiedFile(staging)
        try Task.checkCancellation()
        return try ExportPublication.publish(staging, expected: encoded.identity, to: destination)
    }

    private func videoReader(_ asset: AVURLAsset, on queue: isolated MediaReaderQueue) async throws
        -> (AVAssetReader, AVAssetReaderTrackOutput, AVAssetTrack) {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let reader = try AVAssetReader(asset: asset)
        let settings = try await Self.videoPixelSettings(for: track)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(output)
        return (reader, output, track)
    }
}

extension SonyColor {
    /// Decodes a normalized S-Log3 value from either a full-range buffer (`code / 1023`)
    /// or a 10-bit video-range buffer (`(code - 64) / 876`).
    static func decode(_ encoded: Float, videoRange: Bool) -> Float {
        decode(videoRange ? (encoded * 876 + 64) / 1023 : encoded)
    }
}

enum VideoDecode {
    /// Camera log bypasses display transfer decoding. Display follows each buffer's own tag.
    static func effectiveTransfer(_ pixels: CVPixelBuffer, input: InputProfile) -> VideoTransfer? {
        if input.isLog { return nil }
        return input.hdrTransferOverride ?? VideoTransfer.of(pixels)
    }

    /// Maps Core Image's video-range YCbCr→RGB output (`(Y - 64) / 876` for 10-bit,
    /// `(Y - 16) / 219` for 8-bit) back to normalized camera code (`Y / 1023` or `Y / 255`).
    static func videoRangeScaleOffset(for pixelFormat: OSType) -> (scale: Double, offset: Double)? {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10:
            return (876.0 / 1023.0, 64.0 / 1023.0)
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr8,
             kCVPixelFormatType_422YpCbCr8_yuvs:
            return (219.0 / 255.0, 16.0 / 255.0)
        default:
            return nil
        }
    }

    static func applyRangeAffine(_ image: CIImage, scale: Double, offset: Double) -> CIImage {
        rangeAffineKernel.apply(extent: image.extent,
                                arguments: [image, NSNumber(value: scale), NSNumber(value: offset)]) ?? image
    }

    static func rec709EncodedImage(_ pixels: CVPixelBuffer, primaries: String?, workingSpace: CGColorSpace) -> CIImage {
        guard let primaries, primaries != (kCVImageBufferColorPrimaries_ITU_R_709_2 as String) else {
            return CIImage(cvPixelBuffer: pixels, options: [.colorSpace: workingSpace])
        }
        let attachments: [CFString: Any] = [
            kCVImageBufferColorPrimariesKey: primaries as CFString,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        ]
        if let space = CVImageBufferCreateColorSpaceFromAttachments(attachments as CFDictionary)?.takeRetainedValue() {
            return CIImage(cvPixelBuffer: pixels, options: [.colorSpace: space])
        }
        return CIImage(cvPixelBuffer: pixels, options: [.colorSpace: workingSpace])
    }

    private static let rangeAffineKernel = CIColorKernel(source: """
        kernel vec4 videoRangeToFullCode(__sample pixel, float scale, float offset) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = p.rgb * scale + vec3(offset);
            return premultiply(vec4(rgb, p.a));
        }
        """)!
}
