@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import VideoToolbox

/// A finished Unify video.
public struct UnifyResult: Sendable {
    public var url: URL
    public var duration: Double
    public var frameCount: Int
    public var width: Int
    public var height: Int
    public var hasAudio: Bool
    public var fileSize: Int64
}

public extension Unify {
    /// Render a plan to a new `.mp4`. The destination must not exist; nothing else is left on disk.
    /// Progress is a 0...1 fraction reported at most about four times a second.
    static func render(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                       progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyResult {
        try await renderVerified(sources: sources, plan: plan, options: options, to: destination,
                                 progress: progress).result
    }
}

extension Unify {
    /// `render`, also returning the identity of the published movie, checked immediately after it was
    /// moved to `destination`. Progress reaches 1 only after that check.
    static func renderVerified(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                               progress: (@Sendable (Double) async -> Void)?) async throws
        -> (result: UnifyResult, identity: UnifyFileIdentity) {
        try await render(sources: sources, plan: plan, options: options, to: destination, progress: progress,
                         on: MediaReaderQueue("unify.render"))
    }

    private static func render(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                               progress: (@Sendable (Double) async -> Void)?,
                               on queue: isolated MediaReaderQueue) async throws
        -> (result: UnifyResult, identity: UnifyFileIdentity) {
        try Task.checkCancellation()
        try options.validate()
        guard destination.pathExtension.lowercased() == "mp4" else {
            throw LuttyError.message("Unify videos are written as .mp4 files.")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw LuttyError.message("Output already exists at \(destination.path).")
        }
        let engine = GradeEngine()
        let compositor = try UnifyCompositor(sources: sources, plan: plan, options: options, engine: engine)
        let preparation = plan.hasAudio ? 0.05 : 0
        let mixer = plan.hasAudio ? try await UnifyAudioMixer(sources: sources, plan: plan, options: options, isolation: queue) {
            await progress?($0 * preparation)
        } : nil
        try Task.checkCancellation()

        // Stage on the destination volume in an owner-only folder. Cleanup deletes only this render's movie,
        // by identity once it is known, and removes the folder only if that leaves it empty.
        let folder = try UnifyPrivateFolder(in: destination.deletingLastPathComponent(), prefix: ".lutty-")
        let movieName = "movie.mp4"
        var written: UnifyFileIdentity?
        defer {
            if let written { folder.remove(movieName, ifIdentity: written) } else { folder.removeUnfinished(movieName) }
            folder.removeIfEmpty()
        }
        let staging = folder.url.appending(path: movieName)
        try await UnifyWriter(plan: plan, options: options, compositor: compositor, mixer: mixer)
            .write(to: staging, on: queue) { await progress?(preparation + $0 * (0.99 - preparation)) }
        guard let movie = UnifyObservedFile.regularFile(at: staging) else {
            throw LuttyError.message("The encoded video is missing from its staging folder.")
        }
        written = movie.identity
        try Task.checkCancellation()
        // Never replaces anything at the destination, and confirms the name holds this movie before
        // reporting it finished. A copy made on volumes without exclusive rename leaves the original here
        // for cleanup.
        let published: UnifyFileIdentity
        switch try publishExclusively(staging, movie: movie.identity, to: destination, using: .live) {
        case let .published(identity, _):
            published = identity
        case .failed(EEXIST):
            throw LuttyError.message("Output already exists at \(destination.path).")
        case let .failed(code):
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
        await progress?(1)
        let result = UnifyResult(url: destination, duration: plan.duration, frameCount: plan.frameCount,
                                 width: plan.width, height: plan.height, hasAudio: mixer != nil, fileSize: movie.size)
        return (result, published)
    }
}

public extension Unify {
    /// The composed canvas at a timeline time, for storyboard thumbnails and preview stills.
    static func frame(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, at seconds: Double,
                      engine: GradeEngine = GradeEngine()) async throws -> CIImage {
        try await frame(sources: sources, plan: plan, options: options, at: seconds, engine: engine,
                        on: MediaReaderQueue("unify.frame"))
    }

    private static func frame(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, at seconds: Double,
                              engine: GradeEngine, on queue: isolated MediaReaderQueue) async throws -> CIImage {
        try Task.checkCancellation()
        let compositor = try UnifyCompositor(sources: sources, plan: plan, options: options, engine: engine)
        let time = min(max(0, seconds), max(0, plan.duration - 1 / Double(plan.fps)))
        try await compositor.prepare(at: time, on: queue)
        try Task.checkCancellation()
        let image = try compositor.image(at: time)
        try Task.checkCancellation()
        return image
    }
}

private struct UnifyWriter {
    let plan: UnifyPlan
    let options: UnifyOptions
    let compositor: UnifyCompositor
    let mixer: UnifyAudioMixer?

    private static let timeScale: CMTimeScale = 600

    func write(to url: URL, on queue: isolated MediaReaderQueue,
               progress: @Sendable (Double) async -> Void) async throws {
        try Task.checkCancellation()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        writer.directoryForTemporaryFiles = url.deletingLastPathComponent()
        let settings = videoSettings()
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw LuttyError.message("The video encoder cannot use the requested format.")
        }
        let pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        pictureInput.mediaTimeScale = Self.timeScale
        let picture = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: pictureInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: plan.width,
            kCVPixelBufferHeightKey as String: plan.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        guard writer.canAdd(pictureInput) else { throw LuttyError.message("Could not set up video encoding.") }
        writer.add(pictureInput)

        var soundInput: AVAssetWriterInput?
        let format = try Self.pcmFormat()
        if mixer != nil {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: UnifyAudioMixer.rate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: format)
            guard writer.canAdd(input) else { throw LuttyError.message("Could not add audio to the video.") }
            writer.add(input)
            soundInput = input
        }

        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start video encoding.")
        }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        let canvas = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        var frame = 0
        var pictureFinished = false
        var soundFinished = soundInput == nil
        var nextProgress = ContinuousClock.now
        // Service both inputs as the muxer asks, to keep audio and video interleaved with bounded buffering.
        while !pictureFinished || !soundFinished {
            try Task.checkCancellation()
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Video export stopped.")
            }
            var progressed = false
            if !pictureFinished && pictureInput.isReadyForMoreMediaData {
                if frame < plan.frameCount {
                    let seconds = Double(frame) / Double(plan.fps)
                    try await compositor.prepare(at: seconds, on: queue)
                    try Task.checkCancellation()
                    try autoreleasepool {
                        var buffer: CVPixelBuffer?
                        guard let pool = picture.pixelBufferPool,
                              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                              let buffer else { throw LuttyError.message("Could not allocate a video frame.") }
                        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                        // Dither to 8 bits like production export so fades and blurred fills do not band.
                        let image = ExportDither.apply8Bit(try compositor.image(at: seconds), in: GradeEngine.rec709,
                                                           seed: frame)
                        compositor.engine.context.render(image, to: buffer, bounds: canvas, colorSpace: GradeEngine.rec709)
                        let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(plan.fps))
                        guard picture.append(buffer, withPresentationTime: time) else {
                            throw writer.error ?? LuttyError.message("Could not write a video frame.")
                        }
                    }
                    frame += 1
                    if ContinuousClock.now >= nextProgress {
                        await progress(Double(frame) / Double(max(1, plan.frameCount)))
                        try Task.checkCancellation()
                        nextProgress = ContinuousClock.now.advanced(by: .milliseconds(250))
                    }
                } else {
                    pictureInput.markAsFinished()
                    pictureFinished = true
                }
                progressed = true
            }
            if let soundInput, let mixer, !soundFinished, soundInput.isReadyForMoreMediaData {
                try autoreleasepool {
                    let start = mixer.position
                    if let samples = try mixer.next() {
                        let buffer = try Self.sampleBuffer(samples, at: start, format: format)
                        guard soundInput.append(buffer) else {
                            throw writer.error ?? LuttyError.message("Could not write the audio track.")
                        }
                    } else {
                        soundInput.markAsFinished()
                        soundFinished = true
                    }
                }
                progressed = true
            }
            if !progressed { try await Task.sleep(for: .milliseconds(2)) }
        }
        compositor.removeLayers()
        try Task.checkCancellation()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(plan.frameCount), timescale: CMTimeScale(plan.fps)))
        // Let AVFoundation settle before releasing the writer or removing its staging directory.
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("The Unify video did not finish.")
        }
    }

    private func videoSettings() -> [String: Any] {
        let hevc = options.codec == .hevc
        return [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: plan.width, AVVideoHeightKey: plan.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: hevc ? kVTProfileLevel_HEVC_Main_AutoLevel as String : AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAverageBitRateKey: options.videoBitrate,
                AVVideoExpectedSourceFrameRateKey: plan.fps,
                AVVideoMaxKeyFrameIntervalKey: plan.fps * 2,
            ] as [String: Any],
        ]
    }

    private static func pcmFormat() throws -> CMAudioFormatDescription {
        var description = AudioStreamBasicDescription(
            mSampleRate: UnifyAudioMixer.rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1,
            mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description,
                                                    layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        guard status == noErr, let format else { throw LuttyError.message("Could not set up the audio mix.") }
        return format
    }

    private static func sampleBuffer(_ samples: [Float], at position: Int,
                                     format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        let frames = samples.count / 2
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw LuttyError.message("Could not allocate audio.") }
        status = samples.withUnsafeBytes { data in
            CMBlockBufferReplaceDataBytes(with: data.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: bytes)
        }
        guard status == kCMBlockBufferNoErr else { throw LuttyError.message("Could not allocate audio.") }
        var sample: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: CMTimeScale(UnifyAudioMixer.rate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw LuttyError.message("Could not prepare audio for encoding.") }
        return sample
    }
}
