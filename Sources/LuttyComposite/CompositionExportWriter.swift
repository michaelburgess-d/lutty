import AudioToolbox
@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Supplies one composited working-space `CIImage` per output frame timestamp.
public protocol CompositionFrameRenderer: Sendable {
    func renderFrame(at masterTime: CMTime, frameIndex: Int) throws -> CIImage
}

/// Streams Float32 PCM audio buffers into `CompositionExportPipeline`.
public protocol CompositionAudioProvider: Sendable {
    func nextPCMChunk(maxFrames: Int) throws -> AVAudioPCMBuffer?
}

/// Container, codec, color, and audio encoding parameters for `CompositionExportPipeline`.
public struct CompositionDeliverySettings: Equatable, Sendable {
    public enum AudioCodec: String, CaseIterable, Codable, Equatable, Sendable {
        case aac
        case pcm24
    }

    public var container: MediaFormats.VideoContainer
    public var codec: MediaFormats.VideoCodec
    public var dynamicRange: DynamicRange
    /// When `dynamicRange == .hlg`, restores HDR highlight headroom above the BT.2408 knee.
    public var expandHDRHighlights: Bool
    public var videoBitrate: Int
    public var audioCodec: AudioCodec
    public var audioBitrate: Int
    public var audioSampleRate: Double
    public var audioChannels: Int
    public var optimizeForNetworkUse: Bool
    public var stallTimeout: Duration
    public var audioChunkFrames: Int

    public init(
        container: MediaFormats.VideoContainer = .mp4,
        codec: MediaFormats.VideoCodec = .h264,
        dynamicRange: DynamicRange = .sdr,
        expandHDRHighlights: Bool = false,
        videoBitrate: Int = 8_000_000,
        audioCodec: AudioCodec = .aac,
        audioBitrate: Int = 192_000,
        audioSampleRate: Double = CompositionAudioMixer.defaultSampleRate,
        audioChannels: Int = CompositionAudioMixer.outputChannelCount,
        optimizeForNetworkUse: Bool = true,
        stallTimeout: Duration = .seconds(45),
        audioChunkFrames: Int = 4_096
    ) {
        self.container = container
        self.codec = codec
        self.dynamicRange = dynamicRange
        self.expandHDRHighlights = expandHDRHighlights
        self.videoBitrate = videoBitrate
        self.audioCodec = audioCodec
        self.audioBitrate = audioBitrate
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.optimizeForNetworkUse = optimizeForNetworkUse
        self.stallTimeout = stallTimeout
        self.audioChunkFrames = max(256, audioChunkFrames)
    }
}

/// Verified outcome of a completed `CompositionExportPipeline.export` run.
public struct CompositionExportResult: Equatable, Sendable {
    public let destination: URL
    public let duration: CMTime
    public let frameRate: FrameRate
    public let canvasSize: CGSize
    public let videoFramesWritten: Int
    public let audioFramesWritten: Int64
    public let fileSizeBytes: Int64
    public let receipt: String
    /// The check of the finished file.
    public let delivery: DeliveryRecord

    public init(
        destination: URL,
        duration: CMTime,
        frameRate: FrameRate,
        canvasSize: CGSize,
        videoFramesWritten: Int,
        audioFramesWritten: Int64,
        fileSizeBytes: Int64,
        receipt: String,
        delivery: DeliveryRecord
    ) {
        self.destination = destination
        self.duration = duration
        self.frameRate = frameRate
        self.canvasSize = canvasSize
        self.videoFramesWritten = videoFramesWritten
        self.audioFramesWritten = audioFramesWritten
        self.fileSizeBytes = fileSizeBytes
        self.receipt = receipt
        self.delivery = delivery
    }
}

/// Shared multi-source offline export pipeline built on `ExportPumpState`, `BoundedSampleQueue`,
/// `ExportTrackPump`, `ExportDither`, and `ExportStaging` / `ExportPublication`.
public enum CompositionExportPipeline {
    private struct QueuedVideoFrame: @unchecked Sendable {
        let image: CIImage
        let time: CMTime
        let frameIndex: Int
    }

    private struct PreparedChapter: Sendable {
        let start: CMTime
        let duration: CMTime
        let title: String
    }

    private static let chapterTimescale: CMTimeScale = 600

    /// Exports a rendered video composition, optional mixed audio stream, and optional chapter track
    /// atomically to `destination`. Pass the `engine` the frames are composed with to share its context.
    /// Frames only overlap on the GPU when that context comes from `GradeEngine.overlappedContext()`.
    public static func export(
        duration: CMTime,
        frameRate: FrameRate,
        canvasSize: CGSize,
        delivery: CompositionDeliverySettings = CompositionDeliverySettings(),
        video: any CompositionFrameRenderer,
        audio: (any CompositionAudioProvider)? = nil,
        chapters: [ExportChapter] = [],
        to destination: URL,
        engine: GradeEngine? = nil,
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> CompositionExportResult {
        try validate(duration: duration, canvasSize: canvasSize, delivery: delivery)
        let totalFrames = MultiSourceTimelineClock.frameCount(for: duration, frameRate: frameRate)
        guard totalFrames > 0 else {
            throw LuttyError.message("Composition duration must produce at least one frame.")
        }

        let width = Int(canvasSize.width.rounded())
        let height = Int(canvasSize.height.rounded())
        let outputBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let isEightBit = !delivery.codec.isTenBit

        try Task.checkCancellation()
        let staging = try ExportStaging(beside: destination)
        defer { staging.finish() }

        let stagedURL = staging.url.appending(path: "composition.\(delivery.container.rawValue)")
        let writer = try AVAssetWriter(outputURL: stagedURL, fileType: delivery.container.avFileType)
        writer.shouldOptimizeForNetworkUse = delivery.container == .mp4 && delivery.optimizeForNetworkUse
        writer.directoryForTemporaryFiles = staging.url

        let videoSettings = Self.videoOutputSettings(
            width: width,
            height: height,
            frameRate: frameRate,
            delivery: delivery
        )
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw LuttyError.message("The video encoder cannot use the requested composition format.")
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.mediaTimeScale = CMTimeScale(frameRate.numerator)

        let pixelFormat: OSType = if delivery.codec.isProRes {
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        } else if delivery.codec == .hevc10 {
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        } else {
            kCVPixelFormatType_32BGRA
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
        )
        guard writer.canAdd(videoInput) else {
            throw LuttyError.message("Could not configure video encoding for composition export.")
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audio != nil {
            let audioSettings = try Self.audioOutputSettings(for: delivery)
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw LuttyError.message("The audio encoder cannot use the requested composition format.")
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else {
                throw LuttyError.message("Could not configure audio encoding for composition export.")
            }
            writer.add(input)
            audioInput = input
        }

        let preparedChapters: [PreparedChapter]
        var chapterInput: AVAssetWriterInput?
        var chapterFormatBox: UncheckedBox<CMTextFormatDescription>?
        preparedChapters = Self.prepareChapterSamples(chapters, duration: duration)
        if !preparedChapters.isEmpty {
            let format = try Self.makeChapterTextFormatDescription()
            let input = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            input.marksOutputTrackAsEnabled = false
            input.mediaTimeScale = Self.chapterTimescale
            input.mediaDataLocation = .beforeMainMediaDataNotInterleaved
            guard writer.canAdd(input) else {
                throw LuttyError.message("This export format cannot carry a chapter track.")
            }
            writer.add(input)
            let associationType = AVAssetTrack.AssociationType.chapterList.rawValue
            guard videoInput.canAddTrackAssociation(withTrackOf: input, type: associationType) else {
                throw LuttyError.message("This export format cannot link chapters to the video track.")
            }
            videoInput.addTrackAssociation(withTrackOf: input, type: associationType)
            chapterInput = input
            chapterFormatBox = UncheckedBox(format)
        }

        let videoBuffer = BoundedSampleQueue<QueuedVideoFrame>(capacity: 2)
        let audioBuffer: BoundedSampleQueue<CMSampleBuffer>? = audioInput != nil
            ? BoundedSampleQueue<CMSampleBuffer>(capacity: 8)
            : nil
        let chapterBuffer: BoundedSampleQueue<CMSampleBuffer>? = chapterInput != nil
            ? BoundedSampleQueue<CMSampleBuffer>(capacity: 8)
            : nil
        let videoWriterQueue = DispatchQueue(label: "lutty.composition.video.writer", qos: .userInitiated)
        let audioWriterQueue = DispatchQueue(label: "lutty.composition.audio.writer", qos: .userInitiated)
        let chapterWriterQueue = DispatchQueue(label: "lutty.composition.chapter.writer", qos: .userInitiated)
        let finalizationQueue = DispatchQueue(label: "lutty.composition.finalize", qos: .utility)

        let mixerForAbort = audio as? CompositionAudioMixer
        let trackCount = 1 + (audioInput != nil ? 1 : 0) + (chapterInput != nil ? 1 : 0)
        let pumpState = ExportPumpState(trackCount: trackCount) {
            mixerForAbort?.cancel()
            videoBuffer.close()
            audioBuffer?.close()
            chapterBuffer?.close()
        }

        try Task.checkCancellation()
        try staging.requireUnused(stagedURL)
        let beforeStart = try staging.writerEntries()
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start composition export.")
        }
        try staging.recordMovie(stagedURL, since: beforeStart)
        writer.startSession(atSourceTime: .zero)

        let context = engine?.context ?? GradeEngine.overlappedContext()
        let blackCanvas = CIImage(color: .black).cropped(to: outputBounds)
        let videoFramesWrittenLock = OSAllocatedUnfairLock(initialState: 0)
        let audioFramesWrittenLock = OSAllocatedUnfairLock(initialState: Int64(0))
        let nextVideoFrameIndex = OSAllocatedUnfairLock(initialState: 0)

        // Used only on `videoWriterQueue`.
        let renderWindow = OrderedRenderWindow(context: context) { [weak writer] buffer, time in
            guard let writer else { throw CancellationError() }
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? LuttyError.message("Could not write a composition video frame.")
            }
            videoFramesWrittenLock.withLock { $0 += 1 }
        }

        let videoPump = ExportTrackPump(
            label: "composition.video",
            writerQueue: videoWriterQueue,
            buffer: videoBuffer,
            input: videoInput,
            state: pumpState,
            requiresSamples: true,
            read: {
                guard !pumpState.isAborted else { return nil }
                let index = nextVideoFrameIndex.withLock { current -> Int in
                    let value = current
                    current += 1
                    return value
                }
                guard index < totalFrames else { return nil }
                let masterTime = MultiSourceTimelineClock.masterTime(forFrameIndex: index, frameRate: frameRate)
                guard TimelineTimeMath.isTimelineTime(masterTime), masterTime < duration else { return nil }
                let image = try video.renderFrame(at: masterTime, frameIndex: index)
                return QueuedVideoFrame(image: image, time: masterTime, frameIndex: index)
            },
            write: { frame, _ in
                try Self.submitVideoFrame(
                    frame.image,
                    at: frame.time,
                    frameIndex: frame.frameIndex,
                    outputBounds: outputBounds,
                    blackCanvas: blackCanvas,
                    isEightBit: isEightBit,
                    delivery: delivery,
                    adaptor: adaptor,
                    to: renderWindow
                )
                return min(1.0, max(0.0, Double(frame.frameIndex + 1) / Double(totalFrames)))
            },
            flushOne: { try renderWindow.appendOldest() }
        )

        var audioPump: ExportTrackPump<CMSampleBuffer>?
        if let audio, let audioInput, let audioBuffer {
            let packager = PCMSampleBufferPackager()
            let chunkFrames = delivery.audioChunkFrames
            audioPump = ExportTrackPump(
                label: "composition.audio",
                writerQueue: audioWriterQueue,
                buffer: audioBuffer,
                input: audioInput,
                state: pumpState,
                requiresSamples: false,
                read: {
                    guard !pumpState.isAborted else { return nil }
                    guard let pcm = try audio.nextPCMChunk(maxFrames: chunkFrames), pcm.frameLength > 0 else {
                        return nil
                    }
                    return try packager.package(pcm)
                }
            ) { [weak writer] sample, _ in
                guard let writer else { throw CancellationError() }
                guard audioInput.append(sample) else {
                    throw writer.error ?? LuttyError.message("Could not write composition audio samples.")
                }
                let sampleCount = Int64(sample.numSamples)
                audioFramesWrittenLock.withLock { $0 += sampleCount }
                return nil
            }
        }

        var chapterPump: ExportTrackPump<CMSampleBuffer>?
        if let chapterInput, let chapterBuffer, let chapterFormatBox {
            let nextChapterIndex = OSAllocatedUnfairLock(initialState: 0)
            chapterPump = ExportTrackPump(
                label: "composition.chapter",
                writerQueue: chapterWriterQueue,
                buffer: chapterBuffer,
                input: chapterInput,
                state: pumpState,
                requiresSamples: false,
                read: {
                    guard !pumpState.isAborted else { return nil }
                    let idx = nextChapterIndex.withLock { current -> Int in
                        let value = current
                        current += 1
                        return value
                    }
                    guard idx < preparedChapters.count else { return nil }
                    return try Self.makeChapterSampleBuffer(
                        preparedChapters[idx],
                        formatDescription: chapterFormatBox.value
                    )
                }
            ) { [weak writer] sample, _ in
                guard let writer else { throw CancellationError() }
                guard chapterInput.append(sample) else {
                    throw writer.error ?? LuttyError.message("Could not write chapter markers.")
                }
                return nil
            }
        }

        let progressTask = progress.map { report in
            Task {
                var lastFraction = -1.0
                while !Task.isCancelled {
                    let snapshot = pumpState.snapshot()
                    if snapshot.latestFraction > lastFraction {
                        lastFraction = snapshot.latestFraction
                        await report(min(0.99, lastFraction))
                    }
                    if snapshot.isDone { return }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        defer { progressTask?.cancel() }

        videoPump.start()
        audioPump?.start()
        chapterPump?.start()
        defer { withExtendedLifetime((videoPump, audioPump, chapterPump)) {} }

        try await pumpState.wait(timeout: delivery.stallTimeout, phase: "encoding")
        await progressTask?.value

        try Task.checkCancellation()
        guard staging.holdsRecordedFile(stagedURL) else {
            throw ExportPublication.error(ESTALE, at: stagedURL)
        }

        let writerBox = UncheckedBox(writer)
        let finalizing = ExportPumpState(trackCount: 1, onAbort: {})
        finalizationQueue.async {
            guard !finalizing.isAborted else { return }
            let activeWriter = writerBox.value
            activeWriter.endSession(atSourceTime: duration)
            activeWriter.finishWriting {
                if writerBox.value.status == .completed {
                    finalizing.trackDidFinish()
                } else {
                    finalizing.fail(
                        writerBox.value.error ?? LuttyError.message("Composition export did not finish.")
                    )
                }
            }
        }
        try await finalizing.wait(timeout: delivery.stallTimeout, phase: "finalizing")

        try Task.checkCancellation()
        let verified = try staging.verifiedFile(stagedURL)
        try Task.checkCancellation()
        let record = try await DeliveryRecord.beforeDelivery(of: stagedURL, expecting: DeliveryExpectation(
            kind: .video, width: width, height: height, codec: delivery.codec.rawValue,
            container: delivery.container.rawValue, dynamicRange: delivery.dynamicRange,
            audioTracks: audioInput == nil ? 0 : 1, duration: duration.seconds,
            frameDuration: frameRate.frameDuration.seconds))
        let identity = try ExportPublication.publish(stagedURL, expected: verified.identity, to: destination)

        await progress?(1.0)

        return CompositionExportResult(
            destination: destination,
            duration: duration,
            frameRate: frameRate,
            canvasSize: CGSize(width: width, height: height),
            videoFramesWritten: videoFramesWrittenLock.withLock { $0 },
            audioFramesWritten: audioFramesWrittenLock.withLock { $0 },
            fileSizeBytes: verified.size,
            receipt: ExportPublication.receipt(for: identity),
            delivery: record.published(at: destination)
        )
    }

    // MARK: Validation & Settings

    private static func validate(
        duration: CMTime,
        canvasSize: CGSize,
        delivery: CompositionDeliverySettings
    ) throws {
        guard TimelineTimeMath.isTimelineTime(duration), duration > .zero else {
            throw LuttyError.message("Composition duration must be finite and positive.")
        }
        guard canvasSize.width.isFinite, canvasSize.height.isFinite else {
            throw LuttyError.message("Composition canvas dimensions must be finite.")
        }
        let width = Int(canvasSize.width.rounded())
        let height = Int(canvasSize.height.rounded())
        guard width >= 2, height >= 2, width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            throw LuttyError.message("Composition canvas dimensions must be positive even integers.")
        }
        guard delivery.container == .mp4 || delivery.container == .mov else {
            throw LuttyError.message("Composition export supports mp4 and mov containers.")
        }
        guard delivery.codec.supports(delivery.container) else {
            throw LuttyError.message("Codec '\(delivery.codec.rawValue)' is not supported in '\(delivery.container.rawValue)'.")
        }
        guard delivery.dynamicRange == .sdr || delivery.codec.isTenBit else {
            throw LuttyError.message("HLG composition export requires HEVC 10-bit or ProRes.")
        }
        if delivery.audioCodec == .pcm24, delivery.container != .mov {
            throw LuttyError.message("24-bit PCM audio requires the mov container.")
        }
    }

    private static func videoOutputSettings(
        width: Int,
        height: Int,
        frameRate: FrameRate,
        delivery: CompositionDeliverySettings
    ) -> [String: Any] {
        var compression: [String: Any] = [:]
        switch delivery.codec {
        case .proRes, .proResHQ:
            break
        case .hevc, .hevc10:
            compression[AVVideoProfileLevelKey] = (
                delivery.codec == .hevc10
                    ? kVTProfileLevel_HEVC_Main10_AutoLevel
                    : kVTProfileLevel_HEVC_Main_AutoLevel
            ) as String
            compression[AVVideoAverageBitRateKey] = max(100_000, delivery.videoBitrate)
            compression[AVVideoExpectedSourceFrameRateKey] = frameRate.value
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoAverageBitRateKey] = max(100_000, delivery.videoBitrate)
            compression[AVVideoExpectedSourceFrameRateKey] = frameRate.value
        }

        var settings: [String: Any] = [
            AVVideoCodecKey: delivery.codec.avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: delivery.dynamicRange.videoColorProperties,
        ]
        if !compression.isEmpty {
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        return settings
    }

    private static func audioOutputSettings(for delivery: CompositionDeliverySettings) throws -> [String: Any] {
        let channels = max(1, delivery.audioChannels)
        var settings: [String: Any]
        switch delivery.audioCodec {
        case .aac:
            let aac = try AudioExportConfig.validateAndResolveAAC(
                requestedBitrate: delivery.audioBitrate,
                requestedChannels: channels,
                sourceChannels: channels,
                sourceSampleRate: delivery.audioSampleRate
            )
            settings = AudioExportConfig.aacOutputSettings(for: aac)
        case .pcm24:
            settings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: delivery.audioSampleRate,
                AVNumberOfChannelsKey: channels,
            ]
        }
        if let layoutData = standardLayoutData(channels: channels) {
            settings[AVChannelLayoutKey] = layoutData
        }
        return settings
    }

    private static func standardLayoutData(channels: Int) -> Data? {
        let tag: AudioChannelLayoutTag
        switch channels {
        case 1: tag = kAudioChannelLayoutTag_Mono
        case 2: tag = kAudioChannelLayoutTag_Stereo
        default: return nil
        }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = tag
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    // MARK: Video Frame Rendering

    /// Starts rendering a frame. The window appends it later, in order.
    private static func submitVideoFrame(
        _ image: CIImage,
        at time: CMTime,
        frameIndex: Int,
        outputBounds: CGRect,
        blackCanvas: CIImage,
        isEightBit: Bool,
        delivery: CompositionDeliverySettings,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        to window: OrderedRenderWindow
    ) throws {
        var pixelBuffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
              let buffer = pixelBuffer else {
            throw LuttyError.message("Could not allocate a composition export pixel buffer.")
        }
        delivery.dynamicRange.tag(buffer)

        let prepared: CIImage
        if image.extent.isInfinite {
            prepared = image.cropped(to: outputBounds)
        } else if image.extent.isEmpty {
            prepared = blackCanvas
        } else if image.extent == outputBounds {
            prepared = image
        } else {
            prepared = ProductionExport.resample(image, to: outputBounds.size)
        }
        let opaque = prepared.composited(over: blackCanvas).cropped(to: outputBounds)

        let quantized: CIImage
        switch delivery.dynamicRange {
        case .hlg:
            quantized = HDRTransform.hlgSignal(opaque, sourceIsHDR: delivery.expandHDRHighlights)
        case .sdr:
            quantized = isEightBit
                ? ExportDither.apply8Bit(opaque, in: GradeEngine.rec709, seed: frameIndex)
                : opaque
        }

        try window.submit(quantized, to: buffer, bounds: outputBounds, colorSpace: GradeEngine.rec709, at: time)
    }

    // MARK: Audio Packaging

    /// Packages Float32 `AVAudioPCMBuffer` chunks into packed interleaved Float32 `CMSampleBuffer`s
    /// with monotonically advancing frame timestamps. Accessed solely on the audio reader queue.
    private final class PCMSampleBufferPackager: @unchecked Sendable {
        private var frameCursor: Int64 = 0
        private var cachedRate: Double = 0
        private var cachedChannels: Int = 0
        private var cachedFormat: CMAudioFormatDescription?
        private var interleavedScratch: [Float] = []

        func package(_ buffer: AVAudioPCMBuffer) throws -> CMSampleBuffer {
            let frames = Int(buffer.frameLength)
            let channels = Int(buffer.format.channelCount)
            let rate = buffer.format.sampleRate
            guard frames > 0, channels > 0, rate > 0 else {
                throw LuttyError.message("Composition audio provider returned an empty or invalid PCM buffer.")
            }

            let formatDescription = try resolveFormatDescription(rate: rate, channels: channels)
            let sampleCount = frames * channels
            if interleavedScratch.count < sampleCount {
                interleavedScratch = [Float](repeating: 0, count: sampleCount)
            }

            if buffer.format.isInterleaved {
                guard let firstBuffer = buffer.audioBufferList.pointee.mBuffers.mData?
                    .assumingMemoryBound(to: Float.self) else {
                    throw LuttyError.message("Composition audio PCM buffer has no float sample data.")
                }
                interleavedScratch.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: firstBuffer, count: sampleCount)
                }
            } else {
                guard let channelData = buffer.floatChannelData else {
                    throw LuttyError.message("Composition audio PCM buffer has no float channel data.")
                }
                for frame in 0..<frames {
                    let row = frame * channels
                    for ch in 0..<channels {
                        interleavedScratch[row + ch] = channelData[ch][frame]
                    }
                }
            }

            let byteCount = sampleCount * MemoryLayout<Float>.size
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block
            ) == kCMBlockBufferNoErr, let block else {
                throw LuttyError.message("Could not allocate composition audio block buffer.")
            }

            let copyStatus = interleavedScratch.withUnsafeBytes { raw in
                CMBlockBufferReplaceDataBytes(
                    with: raw.baseAddress!,
                    blockBuffer: block,
                    offsetIntoDestination: 0,
                    dataLength: byteCount
                )
            }
            guard copyStatus == kCMBlockBufferNoErr else {
                throw LuttyError.message("Could not copy composition audio samples.")
            }

            let pts = AudioEditing.time(ofFrame: frameCursor, rate: rate)
            frameCursor += Int64(frames)

            var sampleBuffer: CMSampleBuffer?
            guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDescription,
                sampleCount: frames,
                presentationTimeStamp: pts,
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            ) == noErr, let sampleBuffer else {
                throw LuttyError.message("Could not create composition audio sample buffer.")
            }
            return sampleBuffer
        }

        private func resolveFormatDescription(rate: Double, channels: Int) throws -> CMAudioFormatDescription {
            if let cachedFormat, cachedRate == rate, cachedChannels == channels {
                return cachedFormat
            }
            var stream = AudioStreamBasicDescription(
                mSampleRate: rate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
                mBytesPerPacket: UInt32(channels * MemoryLayout<Float>.size),
                mFramesPerPacket: 1,
                mBytesPerFrame: UInt32(channels * MemoryLayout<Float>.size),
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32,
                mReserved: 0
            )
            var description: CMAudioFormatDescription?
            let status: OSStatus
            if let layoutData = CompositionExportPipeline.standardLayoutData(channels: channels) {
                status = layoutData.withUnsafeBytes { bytes in
                    CMAudioFormatDescriptionCreate(
                        allocator: kCFAllocatorDefault,
                        asbd: &stream,
                        layoutSize: bytes.count,
                        layout: bytes.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self),
                        magicCookieSize: 0,
                        magicCookie: nil,
                        extensions: nil,
                        formatDescriptionOut: &description
                    )
                }
            } else {
                status = CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: &stream,
                    layoutSize: 0,
                    layout: nil,
                    magicCookieSize: 0,
                    magicCookie: nil,
                    extensions: nil,
                    formatDescriptionOut: &description
                )
            }
            guard status == noErr, let description else {
                throw LuttyError.message("Could not describe composition audio PCM format.")
            }
            cachedRate = rate
            cachedChannels = channels
            cachedFormat = description
            return description
        }
    }

    // MARK: Chapter Track Packaging (3GPP tx3g)

    /// Converts `[ExportChapter]` into contiguous, gap-free chapter spans covering `[0, duration)`, or none when no
    /// chapter falls inside it.
    private static func prepareChapterSamples(_ chapters: [ExportChapter], duration: CMTime) -> [PreparedChapter] {
        let totalSeconds = duration.seconds
        guard totalSeconds.isFinite, totalSeconds > 0,
              let endTicks = Int64(exactly: (totalSeconds * Double(chapterTimescale)).rounded(.up)), endTicks > 0
        else { return [] }
        let ordered = chapters
            .filter { $0.seconds.isFinite && $0.seconds >= -1e-9 && $0.seconds < totalSeconds - 1e-9 }
            .sorted { $0.seconds < $1.seconds }
        guard let first = ordered.first else { return [] }

        var entries: [(ticks: Int64, title: String)] = []
        if ExportChapter.wholeSeconds(first.seconds) > 0 {
            entries.append((0, "Opening"))
        }
        for chapter in ordered {
            // Every chapter needs at least one tick before the end, or players drop it.
            // Stay in the listed second. Rounding 1.9999 up could erase a chapter at 2.0.
            let ticks = entries.isEmpty
                ? 0 : min(endTicks - 1, Int64((max(0, chapter.seconds) * Double(chapterTimescale)).rounded(.down)))
            if let last = entries.last, ticks <= last.ticks { continue }
            entries.append((ticks, ExportChapter.singleLineTitle(chapter.title)))
        }
        return entries.indices.map { index in
            let start = CMTime(value: entries[index].ticks, timescale: chapterTimescale)
            let end = index + 1 < entries.count
                ? CMTime(value: entries[index + 1].ticks, timescale: chapterTimescale) : duration
            return PreparedChapter(start: start, duration: end - start, title: entries[index].title)
        }
    }

    /// Creates a 3GPP Timed Text (`tx3g`) `CMTextFormatDescription` accepted by `AVAssetWriter`
    /// for disabled `.chapterList` text tracks in both `.mp4` and `.mov` containers.
    private static func makeChapterTextFormatDescription() throws -> CMTextFormatDescription {
        // ISO/IEC 14496-12 / 3GPP TS 26.245 TextSampleEntry ('tx3g', 68 bytes) with 'ftab' ("Helvetica").
        let atom: [UInt8] = [
            // SampleEntry header (16 bytes): size = 68, type = 'tx3g', reserved(6), data_reference_index = 1
            0x00, 0x00, 0x00, 0x44,
            0x74, 0x78, 0x33, 0x67,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x01,
            // TextSampleEntry (18 bytes): displayFlags(4), hJust(1), vJust(1), bgRGBA(4), defaultTextBox(8)
            0x00, 0x00, 0x00, 0x00,
            0x00,
            0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            // StyleRecord (12 bytes): startChar(2), endChar(2), fontID=1(2), face(1), fontSize=12(1), fgRGBA(4)
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x01,
            0x00,
            0x0C,
            0xFF, 0xFF, 0xFF, 0xFF,
            // FontTableBox ('ftab', 22 bytes): size=22, type='ftab', count=1, fontID=1, nameLen=9, "Helvetica"
            0x00, 0x00, 0x00, 0x16,
            0x66, 0x74, 0x61, 0x62,
            0x00, 0x01,
            0x00, 0x01,
            0x09,
            0x48, 0x65, 0x6C, 0x76, 0x65, 0x74, 0x69, 0x63, 0x61,
        ]

        var formatDescription: CMTextFormatDescription?
        let status: OSStatus = atom.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return kCMFormatDescriptionError_InvalidParameter
            }
            return CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                allocator: kCFAllocatorDefault,
                bigEndianTextDescriptionData: base,
                size: raw.count,
                flavor: nil,
                mediaType: kCMMediaType_Text,
                formatDescriptionOut: &formatDescription
            )
        }
        guard status == noErr, let formatDescription else {
            throw LuttyError.message("Could not configure the chapter track format for export.")
        }
        return formatDescription
    }

    /// Packages one `tx3g` chapter title sample (`2-byte big-endian UTF-8 byte length` + `UTF-8 bytes`).
    private static func makeChapterSampleBuffer(
        _ chapter: PreparedChapter,
        formatDescription: CMTextFormatDescription
    ) throws -> CMSampleBuffer {
        var utf8 = Array(chapter.title.utf8)
        if utf8.count > Int(UInt16.max) {
            // Cut between characters, not inside one.
            var end = Int(UInt16.max)
            while end > 0, utf8[end] & 0xC0 == 0x80 { end -= 1 }
            utf8.removeSubrange(end...)
        }
        let length = UInt16(utf8.count)
        var payload = Data(capacity: 2 + utf8.count)
        payload.append(UInt8(length >> 8))
        payload.append(UInt8(length & 0xFF))
        payload.append(contentsOf: utf8)

        let byteCount = payload.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else {
            throw LuttyError.message("Could not allocate a chapter sample buffer.")
        }

        let copyStatus = payload.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            throw LuttyError.message("Could not copy chapter title bytes.")
        }

        var timing = CMSampleTimingInfo(
            duration: chapter.duration,
            presentationTimeStamp: chapter.start,
            decodeTimeStamp: .invalid
        )
        var sampleSize = byteCount
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            throw LuttyError.message("Could not create a chapter sample buffer.")
        }
        return sampleBuffer
    }
}
