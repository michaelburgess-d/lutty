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
        guard reader.startReading(),
              let sample = output.copyNextSampleBuffer(),
              let pixels = sample.imageBuffer else {
            throw reader.error ?? LuttyError.message("Could not decode the first video frame.")
        }
        reader.cancelReading()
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

    func exportVideo(from source: URL, with grade: Grade, to destination: URL,
                     maximumDuration: Double = 3) async throws {
        _ = try await exportVideoVerified(from: source, with: grade, to: destination, maximumDuration: maximumDuration)
    }

    package func exportVideoVerified(from source: URL, with grade: Grade, to destination: URL,
                                     maximumDuration: Double = 3) async throws -> UnifyFileIdentity {
        try grade.timeline.requireUnretimedPlayback()
        var exportGrade = grade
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
                let report = try await depthResolver.analyze(
                    source: source,
                    grade: exportGrade,
                    scope: .clip,
                    sourceTime: nil,
                    maximumSourceSeconds: maximumDuration
                )
                exportGrade.depthMap = report.map
                let maskResolver = SmartMaskResolver.override ?? .live
                exportGrade = try await maskResolver.resolve(exportGrade, source: source)
            }
        }
        let asset = try await MediaFormats.prepareVideoAsset(source)
        return try await exportVideo(asset, with: exportGrade, to: destination, maximumDuration: maximumDuration,
                                     on: MediaReaderQueue("video.export"))
    }

    private func exportVideo(_ asset: AVURLAsset, with grade: Grade, to destination: URL,
                             maximumDuration: Double, on queue: isolated MediaReaderQueue) async throws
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
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? LuttyError.message("Could not start video export.")
        }
        try folder.recordMovie(staging, since: beforeStart)
        writer.startSession(atSourceTime: .zero)
        var start: CMTime?
        var frameIndex = 0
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
            let image = geometry.present(pixels, using: self, input: grade.input)
            let sourceIsHDR = Self.receivesHDRInputTransform(pixels, input: grade.input)
            let result = render(image, with: grade, at: time.seconds, sourceTime: pts, sourceIsHDR: sourceIsHDR)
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
        if let error = reader.error { throw error }
        guard start != nil else { throw LuttyError.message("No video frames were decoded.") }
        try Task.checkCancellation()
        guard folder.holdsRecordedFile(staging) else { throw ExportPublication.error(ESTALE, at: staging) }
        writerInput.markAsFinished()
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

/// Extends a video track's first picture back to `0` when sound starts at `0` but the first
/// video sample arrives later (such as Zoom's ~0.021 s lead-in), holding it until the second
/// picture is due without shifting later frames or audio.
package enum LeadingPicture {
    /// Asset-timeline presentation span of the first video sample when it starts strictly after `0`.
    package struct Span: Equatable, Sendable {
        /// Asset-timeline presentation time of the first picture (`> .zero`).
        package let firstStart: CMTime
        /// Asset-timeline presentation time when the second picture is due (or end of the first edit).
        package let firstEnd: CMTime
    }

    /// Resolves the source time to sample for `requested`, holding the first picture across `[0, firstPicture)`.
    package static func frameTime(for requested: CMTime, firstPicture: CMTime?) -> CMTime {
        guard TimelineTimeMath.isTimelineTime(requested), requested >= .zero,
              let firstPicture, TimelineTimeMath.isTimelineTime(firstPicture),
              firstPicture > .zero, requested < firstPicture else {
            return requested
        }
        return firstPicture
    }

    /// Resolves the output presentation time of a decoded picture during export.
    /// The very first picture of a non-gap timeline starting at `0` is stamped at `0` so it holds
    /// until the second picture is due; later frames and user-created gaps stay untouched.
    package static func exportTime(for sampleTime: CMTime, isFirstPicture: Bool, startsWithGap: Bool) -> CMTime {
        guard isFirstPicture, !startsWithGap,
              TimelineTimeMath.isTimelineTime(sampleTime), sampleTime > .zero else {
            return sampleTime
        }
        return .zero
    }

    /// Returns the first picture's asset-timeline span when it starts strictly after `0`, or `nil` otherwise.
    package static func span(of track: AVAssetTrack) async throws -> Span? {
        let (timeRange, segments, minFrameDuration, nominalFrameRate) = try await track.load(
            .timeRange, .segments, .minFrameDuration, .nominalFrameRate
        )
        return span(
            of: track,
            timeRange: timeRange,
            segments: segments,
            minFrameDuration: minFrameDuration,
            nominalFrameRate: nominalFrameRate
        )
    }

    /// Synchronous overload using already-loaded track metadata.
    package static func span(
        of track: AVAssetTrack,
        timeRange: CMTimeRange,
        segments: [AVAssetTrackSegment],
        minFrameDuration: CMTime,
        nominalFrameRate: Float
    ) -> Span? {
        let edits = segments.isEmpty
            ? [CMTimeMapping(source: timeRange, target: timeRange)]
            : segments.filter { !$0.isEmpty }.map(\.timeMapping)
        guard let firstEdit = edits.first,
              firstEdit.target.isValid, !firstEdit.target.isEmpty,
              firstEdit.source.isValid, !firstEdit.source.isEmpty else {
            return nil
        }

        var firstStart = firstEdit.target.start
        var firstEnd = firstEdit.target.end
        var resolvedFromCursor = false

        if let cursor = track.makeSampleCursor(presentationTimeStamp: firstEdit.source.start) {
            if cursor.presentationTimeStamp < firstEdit.source.start {
                _ = cursor.stepInPresentationOrder(byCount: 1)
            }
            let pts = cursor.presentationTimeStamp
            if firstEdit.source.containsTime(pts) {
                let mappedStart = CMTimeMapTimeFromRangeToRange(pts, fromRange: firstEdit.source, toRange: firstEdit.target)
                let mediaEnd: CMTime
                if cursor.stepInPresentationOrder(byCount: 1) == 1 {
                    mediaEnd = min(cursor.presentationTimeStamp, firstEdit.source.end)
                } else {
                    let sampleEnd = TimelineTimeMath.add(pts, cursor.currentSampleDuration)
                    mediaEnd = (TimelineTimeMath.isTimelineTime(sampleEnd) && sampleEnd > pts)
                        ? min(sampleEnd, firstEdit.source.end)
                        : firstEdit.source.end
                }
                let mappedEnd = CMTimeMapTimeFromRangeToRange(mediaEnd, fromRange: firstEdit.source, toRange: firstEdit.target)
                if TimelineTimeMath.isTimelineTime(mappedStart), TimelineTimeMath.isTimelineTime(mappedEnd),
                   mappedEnd > mappedStart {
                    firstStart = mappedStart
                    firstEnd = mappedEnd
                    resolvedFromCursor = true
                }
            }
        }

        if !resolvedFromCursor {
            let fps = nominalFrameRate.isFinite && nominalFrameRate > 0 ? Double(nominalFrameRate) : 30
            let step = ExportVideoSource.resolvedFrameDuration(
                minFrameDuration: minFrameDuration,
                timeScale: max(1, firstEdit.target.start.timescale),
                fps: fps
            )
            let fallbackEnd = TimelineTimeMath.add(firstStart, step)
            if TimelineTimeMath.isTimelineTime(fallbackEnd), fallbackEnd > firstStart {
                firstEnd = min(firstEdit.target.end, fallbackEnd)
            }
        }

        guard TimelineTimeMath.isTimelineTime(firstStart), firstStart > .zero,
              TimelineTimeMath.isTimelineTime(firstEnd), firstEnd > firstStart else {
            return nil
        }
        return Span(firstStart: firstStart, firstEnd: firstEnd)
    }

    /// Builds an immutable playback composition extending the first video picture back to `0` when
    /// `original`'s video track starts strictly after `0`. Returns `original` unchanged for normal clips.
    package static func playbackAsset(from original: AVURLAsset) async throws -> AVAsset {
        guard let videoTrack = try await original.loadTracks(withMediaType: .video).first,
              let span = try await span(of: videoTrack) else {
            return original
        }
        let (videoRange, videoScale, videoEnabled, videoLang, videoExtLang, transform) = try await videoTrack.load(
            .timeRange, .naturalTimeScale, .isEnabled, .languageCode, .extendedLanguageTag, .preferredTransform
        )
        let firstEnd = min(span.firstEnd, videoRange.end)
        let firstRange = CMTimeRange(start: span.firstStart, end: firstEnd)
        guard firstRange.isValid, firstRange.duration > .zero, firstEnd > .zero else {
            return original
        }

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw LuttyError.message("Could not create a playback video track.")
        }
        compVideo.naturalTimeScale = videoScale
        compVideo.isEnabled = videoEnabled
        compVideo.languageCode = videoLang
        compVideo.extendedLanguageTag = videoExtLang
        compVideo.preferredTransform = transform

        try compVideo.insertTimeRange(firstRange, of: videoTrack, at: .zero)
        let insertedEnd = compVideo.segments.last?.timeMapping.target.end ?? .zero
        if insertedEnd > .zero, firstEnd != insertedEnd {
            compVideo.scaleTimeRange(CMTimeRange(start: .zero, duration: insertedEnd), toDuration: firstEnd)
        }
        if firstEnd < videoRange.end {
            let tailRange = CMTimeRange(start: firstEnd, end: videoRange.end)
            let tailStart = compVideo.segments.last?.timeMapping.target.end ?? firstEnd
            try compVideo.insertTimeRange(tailRange, of: videoTrack, at: tailStart)
        }

        for audioTrack in try await original.loadTracks(withMediaType: .audio) {
            let (audioRange, audioScale, audioEnabled, audioLang, audioExtLang) = try await audioTrack.load(
                .timeRange, .naturalTimeScale, .isEnabled, .languageCode, .extendedLanguageTag
            )
            let audioStart = max(.zero, audioRange.start)
            let clippedAudio = CMTimeRange(start: audioStart, end: audioRange.end)
            guard clippedAudio.isValid, clippedAudio.duration > .zero else { continue }
            guard let compAudio = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                throw LuttyError.message("Could not create a playback audio track.")
            }
            compAudio.naturalTimeScale = audioScale
            compAudio.isEnabled = audioEnabled
            compAudio.languageCode = audioLang
            compAudio.extendedLanguageTag = audioExtLang
            try compAudio.insertTimeRange(clippedAudio, of: audioTrack, at: audioStart)
        }

        guard let built = composition.copy() as? AVComposition else {
            return original
        }
        MediaFormats.retainVideoLease(from: original, in: built)
        return built
    }
}
