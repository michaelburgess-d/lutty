@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import VideoToolbox
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// A finished Unify video.
public struct UnifyResult: Sendable {
    public var url: URL
    public var duration: Double
    public var frameCount: Int
    public var width: Int
    public var height: Int
    public var hasAudio: Bool
    public var fileSize: Int64
    /// Quick delivery check run on the staged file right before publication.
    public var delivery: DeliveryRecord
}

public extension Unify {
    /// Render a plan to a new `.mp4`. The destination must not exist. A failed copy may report
    /// `UnifyPartialPublication` with the path to check.
    /// Progress is a 0...1 fraction reported at most about four times a second.
    static func render(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                       progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyResult {
        try await renderVerified(sources: sources, plan: plan, options: options, to: destination,
                                 progress: progress).result
    }
}

extension Unify {
    /// `render`, also returning the identity of the published movie, checked immediately after it was
    /// published at `destination`. Progress reaches 1 only after that check.
    public static func renderVerified(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions,
                                      to destination: URL,
                                      progress: (@Sendable (Double) async -> Void)? = nil) async throws
        -> (result: UnifyResult, identity: UnifyFileIdentity) {
        try await renderVerified(sources: sources, plan: plan, options: options, to: destination,
                                 pump: UnifyWriterPump(), progress: progress)
    }

    static func renderVerified(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions,
                               to destination: URL, pump: UnifyWriterPump,
                               progress: (@Sendable (Double) async -> Void)? = nil) async throws
        -> (result: UnifyResult, identity: UnifyFileIdentity) {
        try await render(sources: sources, plan: plan, options: options, to: destination, pump: pump,
                         progress: progress, on: MediaReaderQueue("unify.render"))
    }

    private static func render(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                               pump: UnifyWriterPump, progress: (@Sendable (Double) async -> Void)?,
                               on queue: isolated MediaReaderQueue) async throws
        -> (result: UnifyResult, identity: UnifyFileIdentity) {
        try Task.checkCancellation()
        try options.validate()
        guard destination.pathExtension.lowercased() == "mp4" else {
            throw LuttyError.message("Reels are written as .mp4 files.")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw UnifyPublicationFailure("Output already exists at \(destination.path)", url: destination, code: EEXIST)
        }
        for source in sources {
            try VoiceReplacementMixer.refuseUnsupportedExport(
                clipName: source.url.lastPathComponent, audio: source.grade.audio, exportKind: "Reel"
            )
        }
        let engine = GradeEngine(context: GradeEngine.overlappedContext())
        let replacementSessions = try await UnifyCompositor.openPictureReplacementSessions(for: sources)
        defer { replacementSessions.values.forEach { $0.close() } }
        let compositor = try UnifyCompositor(sources: sources, plan: plan, options: options, engine: engine,
                                             pictureReplacementSessions: replacementSessions)
        let preparation = plan.hasAudio ? 0.05 : 0
        let mixer = plan.hasAudio ? try await UnifyAudioMixer(sources: sources, plan: plan, options: options, isolation: queue) {
            await progress?($0 * preparation)
        } : nil
        try Task.checkCancellation()

        let folder = try UnifyPrivateFolder(beside: destination, prefix: ".lutty-")
        let movieName = UnifyStaging.movieName
        let staging = folder.url.appending(path: movieName)
        var owned = [String: UnifyFileIdentity]()
        defer {
            for (name, identity) in owned { folder.remove(name, ifIdentity: identity) }
            folder.removeIfEmpty()
        }
        let sound = mixer.map(UnifyMixAhead.init)
        do {
            try await UnifyWriter(plan: plan, options: options, compositor: compositor, sound: sound)
                .write(in: folder, owned: &owned, pump: pump, on: queue) {
                    await progress?(preparation + $0 * (0.99 - preparation))
                }
        } catch {
            await sound?.stop()
            await compositor.stopOpening(on: queue)
            throw ExportFailure.locatingDiskFull(error, writing: staging)
        }
        guard let movie = folder.regularFile(movieName), movie.identity == owned[movieName] else {
            throw LuttyError.message("The encoded video changed in its staging folder.")
        }
        try Task.checkCancellation()
        let expectation = DeliveryExpectation(
            kind: .video,
            width: plan.width,
            height: plan.height,
            codec: options.codec.rawValue,
            container: "mp4",
            dynamicRange: .sdr,
            audioTracks: mixer == nil ? 0 : 1,
            duration: plan.duration,
            frameDuration: plan.fps > 0 ? 1.0 / Double(plan.fps) : nil
        )
        let delivery = try await DeliveryRecord.beforeDelivery(of: staging, expecting: expectation)
        try Task.checkCancellation()
        // Never replaces anything at the destination, and confirms the name holds this movie before
        // reporting it finished. A copy made on volumes without exclusive rename leaves the original here
        // for cleanup.
        let published: UnifyFileIdentity
        switch try publishExclusively(staging, movie: movie.identity, to: destination, using: .live) {
        case let .published(identity, _):
            published = identity
        case .failed(EEXIST):
            throw UnifyPublicationFailure("Output already exists at \(destination.path)", url: destination, code: EEXIST)
        case let .failed(code):
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
        await progress?(1)
        let result = UnifyResult(url: destination, duration: plan.duration, frameCount: plan.frameCount,
                                 width: plan.width, height: plan.height, hasAudio: mixer != nil, fileSize: movie.size,
                                 delivery: delivery.published(at: destination))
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
        let replacementSessions = try await UnifyCompositor.openPictureReplacementSessions(for: sources)
        defer { replacementSessions.values.forEach { $0.close() } }
        let compositor = try UnifyCompositor(sources: sources, plan: plan, options: options, engine: engine,
                                             pictureReplacementSessions: replacementSessions)
        return try await compositor.frame(at: seconds, on: queue)
    }
}

struct UnifyWriter {
    let plan: UnifyPlan
    let options: UnifyOptions
    let compositor: UnifyCompositor
    let sound: UnifyMixAhead?

    private static let timeScale: CMTimeScale = 600

    func write(in folder: UnifyPrivateFolder, owned: inout [String: UnifyFileIdentity],
               pump: UnifyWriterPump, on queue: isolated MediaReaderQueue,
               progress: @Sendable (Double) async -> Void) async throws {
        try Task.checkCancellation()
        let movieName = UnifyStaging.movieName
        let url = folder.url.appending(path: movieName)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        writer.directoryForTemporaryFiles = folder.url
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
        if sound != nil {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: UnifyAudioMixer.rate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: format)
            guard writer.canAdd(input) else { throw LuttyError.message("Could not add audio to the video.") }
            writer.add(input)
            soundInput = input
        }

        let files = FileManager.default
        let beforeStart = try Set(files.contentsOfDirectory(atPath: folder.url.path))
        guard folder.isIntact, !beforeStart.contains(movieName) else {
            throw LuttyError.message("The video staging folder changed before encoding started.")
        }
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start video encoding.")
        }
        // With network optimization the macOS writer creates one Remaker-XXXXXX scratch file
        // synchronously at startup. Track only the new writer entry, before calling user progress.
        guard let movie = folder.regularFile(movieName) else {
            throw LuttyError.message("The video staging folder changed while encoding started.")
        }
        owned[movieName] = movie.identity
        let started = try Set(files.contentsOfDirectory(atPath: folder.url.path))
        let remakers = started.subtracting(beforeStart).filter { name in
            let prefix = "Remaker-"
            guard name.hasPrefix(prefix) else { return false }
            let suffix = name.dropFirst(prefix.count)
            return suffix.count == 6 && suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        if remakers.count == 1, let name = remakers.first {
            owned[name] = folder.regularFile(name)?.identity
        }
        // Unwind the writer before the caller cleans its recorded files. AVAssetWriter.cancelWriting()
        // deletes its output by path, which can belong to a different writer by then.
        writer.startSession(atSourceTime: .zero)

        let canvas = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        let window = OrderedRenderWindow(context: compositor.engine.context) { buffer, time in
            guard picture.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? LuttyError.message("Could not write a video frame.")
            }
        }
        var frame = 0
        var pictureFinished = false
        var soundFinished = soundInput == nil
        var nextProgress = ContinuousClock.now
        // Service both inputs as the muxer asks, to keep audio and video interleaved with bounded buffering.
        try await pump.run(isolation: queue) {
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Video export stopped.")
            }
            var progressed = false
            if !pictureFinished && pump.permitsInput && pictureInput.isReadyForMoreMediaData {
                if frame < plan.frameCount {
                    let seconds = Double(frame) / Double(plan.fps)
                    try await compositor.prepare(at: seconds, on: queue)
                    try Task.checkCancellation()
                    await compositor.openNextLayer(on: queue)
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
                        try window.submit(image, to: buffer, bounds: canvas, colorSpace: GradeEngine.rec709,
                                          at: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(plan.fps)))
                    }
                    frame += 1
                    if ContinuousClock.now >= nextProgress {
                        await progress(Double(frame) / Double(max(1, plan.frameCount)))
                        try Task.checkCancellation()
                        nextProgress = ContinuousClock.now.advanced(by: .milliseconds(250))
                    }
                } else if try !window.appendOldest() {
                    pictureInput.markAsFinished()
                    pictureFinished = true
                }
                progressed = true
            }
            if let soundInput, let sound, !soundFinished, pump.permitsInput, soundInput.isReadyForMoreMediaData {
                switch try sound.next() {
                case .chunk(let samples, let start):
                    try autoreleasepool {
                        guard soundInput.append(try Self.sampleBuffer(samples, at: start, format: format)) else {
                            throw writer.error ?? LuttyError.message("Could not write the audio track.")
                        }
                    }
                    progressed = true
                case .mixing:
                    break
                case .finished:
                    soundInput.markAsFinished()
                    soundFinished = true
                    progressed = true
                }
            }
            return (progressed, pictureFinished && soundFinished)
        }
        await sound?.stop()
        await compositor.stopOpening(on: queue)
        compositor.removeLayers()
        try Task.checkCancellation()
        guard folder.regularFile(movieName)?.identity == movie.identity else {
            throw LuttyError.message("The encoded video changed in its staging folder.")
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(plan.frameCount), timescale: CMTimeScale(plan.fps)))
        // Let AVFoundation settle before releasing the writer or removing its staging directory.
        await writer.finishWriting()
        let failure = writer.status == .failed ? writer.error : nil
        if let failure, ExportFailure.isDiskFull(failure) { throw failure }
        try Task.checkCancellation()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("The reel did not finish.")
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

    static func pcmFormat() throws -> CMAudioFormatDescription {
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

    static func sampleBuffer(_ samples: [Float], at position: Int,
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


/// The muxer can keep reporting .writing even when neither input will accept data again.
struct UnifyWriterPump: Sendable {
    var timeout: Duration = .seconds(30)
    var permitsInput = true

    func run(isolation: isolated (any Actor)? = #isolation, now: () -> ContinuousClock.Instant = { .now },
             step: () async throws -> (progressed: Bool, finished: Bool)) async throws {
        var deadline = now().advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            let (progressed, finished) = try await step()
            if finished { return }
            if progressed {
                deadline = now().advanced(by: timeout)
            } else {
                guard now() < deadline else {
                    throw LuttyError.message("The reel encoder stalled. Neither input made progress for \(timeout).")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }
}
