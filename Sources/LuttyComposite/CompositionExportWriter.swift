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

    /// Exports a rendered video composition and optional mixed audio stream atomically to `destination`.
    /// Pass the `engine` the frames are composed with to share its context. Frames only overlap on the GPU when that
    /// context comes from `GradeEngine.overlappedContext()`.
    public static func export(
        duration: CMTime,
        frameRate: FrameRate,
        canvasSize: CGSize,
        delivery: CompositionDeliverySettings = CompositionDeliverySettings(),
        video: any CompositionFrameRenderer,
        audio: (any CompositionAudioProvider)? = nil,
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

        let videoBuffer = BoundedSampleQueue<QueuedVideoFrame>(capacity: 2)
        let audioBuffer: BoundedSampleQueue<CMSampleBuffer>? = audioInput != nil
            ? BoundedSampleQueue<CMSampleBuffer>(capacity: 8)
            : nil
        let videoWriterQueue = DispatchQueue(label: "lutty.composition.video.writer", qos: .userInitiated)
        let audioWriterQueue = DispatchQueue(label: "lutty.composition.audio.writer", qos: .userInitiated)
        let finalizationQueue = DispatchQueue(label: "lutty.composition.finalize", qos: .utility)

        let mixerForAbort = audio as? CompositionAudioMixer
        let trackCount = 1 + (audioInput != nil ? 1 : 0)
        let pumpState = ExportPumpState(trackCount: trackCount) {
            mixerForAbort?.cancel()
            videoBuffer.close()
            audioBuffer?.close()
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
        defer { withExtendedLifetime((videoPump, audioPump)) {} }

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
}
