import AVFoundation
import CoreAudio
import Foundation

/// Pull-based time stretching for one source range at a time. Keep construction, rendering and
/// release on the owning serial queue. The source is pulled synchronously by offline rendering.
final class IsolatedTimePitch {
    /// The buffer is zero-filled interleaved Float32. Its position is a source frame offset from
    /// the beginning of this run. Supply only frames in the selected raw source range.
    /// The buffer is valid for the duration of the callback.
    typealias Pull = (UnsafeMutableBufferPointer<Float>, Int64) throws -> Void

    private static let blockFrames = 512
    private let channels: Int
    private let format: AVAudioFormat
    private var run: Run?

    init(sampleRate: Int32, channels: Int, layout: Data? = nil) throws {
        let defaultTag: AudioChannelLayoutTag
        switch channels {
        case 1: defaultTag = kAudioChannelLayoutTag_Mono
        case 2: defaultTag = kAudioChannelLayoutTag_Stereo
        case 4: defaultTag = kAudioChannelLayoutTag_Quadraphonic
        case 6: defaultTag = kAudioChannelLayoutTag_MPEG_5_1_A
        default: throw RenderError.unsupportedFormat
        }

        // The output node can raise an Objective-C exception for an out-of-range rate.
        guard (7_350...768_000).contains(sampleRate) else { throw RenderError.unsupportedFormat }
        let channelLayout = if let layout {
            Self.decodeLayout(layout, channels: channels)
        } else {
            AVAudioChannelLayout(layoutTag: defaultTag)
        }
        var stream = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: AVAudioChannelCount(channels), mBitsPerChannel: 32, mReserved: 0)
        guard let channelLayout, Int(channelLayout.channelCount) == channels,
              let tagged = AVAudioFormat(streamDescription: &stream, channelLayout: channelLayout) else {
            throw RenderError.unsupportedFormat
        }
        self.channels = channels
        format = tagged
    }

    func begin(rate: RationalRate, mode: SegmentAudioSpeedMode = .keepPitch, pull: @escaping Pull) throws {
        // A new graph clears the time-pitch window and the source cursor at every range boundary.
        run = nil
        run = try Run(format: format, channels: channels, rate: rate, mode: mode, pull: pull)
    }

    /// Renders exactly the requested interleaved Float32 frames on success. A rendering failure
    /// invalidates the current run. Discard the destination on error and start a new run to recover.
    func render(frames: Int, into destination: UnsafeMutableBufferPointer<Float>) throws {
        guard frames >= 0, frames <= Int.max / channels, destination.count == frames * channels else {
            throw RenderError.invalidDestination
        }
        guard let run else { throw RenderError.notStarted }
        guard frames > 0 else { return }

        do {
            var written = 0
            while written < frames {
                let count = min(Self.blockFrames, frames - written)
                let planes = try run.renderBlock(count)
                for channel in 0..<channels {
                    let plane = planes[channel]
                    for frame in 0..<count {
                        destination[(written + frame) * channels + channel] = plane[frame]
                    }
                }
                written += count
            }
        } catch {
            self.run = nil
            throw run.input.failure ?? error
        }
    }

    static func decodeLayout(_ data: Data, channels: Int) -> AVAudioChannelLayout? {
        data.withUnsafeBytes { bytes in
            let headerSize = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
            guard bytes.count >= headerSize else { return nil }
            let tag = bytes.loadUnaligned(as: AudioChannelLayoutTag.self)

            if tag == kAudioChannelLayoutTag_UseChannelBitmap {
                let bitmapOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelBitmap)!
                let bitmap = bytes.loadUnaligned(fromByteOffset: bitmapOffset, as: UInt32.self)
                guard bitmap.nonzeroBitCount == channels else { return nil }
                var layout = AudioChannelLayout()
                layout.mChannelLayoutTag = tag
                layout.mChannelBitmap = AudioChannelBitmap(rawValue: bitmap)
                return AVAudioChannelLayout(layout: &layout)
            }

            guard tag == kAudioChannelLayoutTag_UseChannelDescriptions else {
                return AVAudioChannelLayout(layoutTag: tag)
            }
            let size = AudioChannelLayoutLabels.byteCount(descriptions: channels)
            let countOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mNumberChannelDescriptions)!
            guard bytes.count >= size,
                  bytes.loadUnaligned(fromByteOffset: countOffset, as: UInt32.self) == UInt32(channels) else {
                return nil
            }
            let aligned = UnsafeMutableRawPointer.allocate(byteCount: size,
                                                           alignment: MemoryLayout<AudioChannelLayout>.alignment)
            defer { aligned.deallocate() }
            aligned.copyMemory(from: bytes.baseAddress!, byteCount: size)
            return AVAudioChannelLayout(layout: aligned.assumingMemoryBound(to: AudioChannelLayout.self))
        }
    }

    private final class Run {
        let input: Input
        private let engine: AVAudioEngine
        private let output: AVAudioPCMBuffer

        init(format: AVAudioFormat, channels: Int, rate: RationalRate, mode: SegmentAudioSpeedMode, pull: @escaping Pull) throws {
            let engine = AVAudioEngine()
            let blockFrames = AVAudioFrameCount(IsolatedTimePitch.blockFrames)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: blockFrames)
            let input = Input(channels: channels, pull: pull)
            let source = AVAudioSourceNode(format: format) { _, _, frames, buffers in
                input.render(frames: Int(frames), buffers: UnsafeMutableAudioBufferListPointer(buffers))
            }
            let effect: AVAudioUnitTimeEffect
            switch mode {
            case .keepPitch:
                let pitch = AVAudioUnitTimePitch()
                pitch.rate = Float(rate.value)
                pitch.overlap = 16.0
                pitch.pitch = 0.0
                effect = pitch
            case .varispeed:
                let varispeed = AVAudioUnitVarispeed()
                varispeed.rate = Float(rate.value)
                effect = varispeed
            case .mute:
                let pitch = AVAudioUnitTimePitch()
                pitch.rate = Float(rate.value)
                effect = pitch
            }
            // Validate both time-effect buses through the throwing API before connecting the graph.
            try effect.auAudioUnit.inputBusses[0].setFormat(format)
            try effect.auAudioUnit.outputBusses[0].setFormat(format)
            engine.attach(source)
            engine.attach(effect)
            engine.connect(source, to: effect, format: format)
            // The default mixer can drop the channels beyond stereo.
            engine.connect(effect, to: engine.outputNode, format: format)
            guard let output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                               frameCapacity: blockFrames) else {
                throw RenderError.unsupportedFormat
            }
            self.engine = engine
            self.output = output
            self.input = input
            do {
                try engine.start()
            } catch {
                throw input.failure ?? error
            }
            if let failure = input.failure { throw failure }
            let rendered = engine.manualRenderingFormat
            guard rendered.channelCount == format.channelCount, rendered.sampleRate == format.sampleRate,
                  rendered.commonFormat == .pcmFormatFloat32, !rendered.isInterleaved,
                  output.format == rendered else {
                throw RenderError.unsupportedFormat
            }
        }

        deinit {
            engine.stop()
        }

        func renderBlock(_ frames: Int) throws -> UnsafePointer<UnsafeMutablePointer<Float>> {
            for _ in 0..<4 {
                let sourcePosition = input.position
                let outputPosition = engine.manualRenderingSampleTime
                output.frameLength = 0
                let status = try engine.renderOffline(AVAudioFrameCount(frames), to: output)
                if let failure = input.failure { throw failure }
                if status == .success {
                    guard output.frameLength == AVAudioFrameCount(frames), let planes = output.floatChannelData else {
                        throw RenderError.incompleteOutput
                    }
                    return planes
                }
                // Retry only when the engine returned no frames and neither clock advanced.
                guard status == .cannotDoInCurrentContext, output.frameLength == 0,
                      outputPosition == engine.manualRenderingSampleTime, sourcePosition == input.position else {
                    throw RenderError.engineStatus(status)
                }
            }
            throw RenderError.engineStatus(.cannotDoInCurrentContext)
        }
    }

    private final class Input {
        private let channels: Int
        private let pull: Pull
        private var scratch: [Float]
        private(set) var position: Int64 = 0
        private(set) var failure: (any Error)?

        init(channels: Int, pull: @escaping Pull) {
            self.channels = channels
            self.pull = pull
            scratch = [Float](repeating: 0, count: IsolatedTimePitch.blockFrames * channels)
        }

        func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) -> OSStatus {
            guard failure == nil else { return kAudioUnitErr_InvalidParameter }
            guard frames > 0 else { return noErr }
            guard frames <= 4_096, position <= Int64.max - Int64(frames), buffers.count == channels,
                  buffers.allSatisfy({ $0.mNumberChannels == 1 && $0.mData != nil &&
                      Int($0.mDataByteSize) >= frames * MemoryLayout<Float>.stride }) else {
                failure = RenderError.invalidSourceBuffer
                return kAudioUnitErr_InvalidParameter
            }

            do {
                var written = 0
                while written < frames {
                    let count = min(IsolatedTimePitch.blockFrames, frames - written)
                    try scratch.withUnsafeMutableBufferPointer { storage in
                        let samples = UnsafeMutableBufferPointer(start: storage.baseAddress, count: count * channels)
                        samples.baseAddress!.update(repeating: 0, count: samples.count)
                        try pull(samples, position)
                        for channel in 0..<channels {
                            let plane = buffers[channel].mData!.assumingMemoryBound(to: Float.self)
                            for frame in 0..<count {
                                plane[written + frame] = samples[frame * channels + channel]
                            }
                        }
                    }
                    // A time effect is downstream, so the callback timestamp is not a source clock.
                    position += Int64(count)
                    written += count
                }
                return noErr
            } catch {
                failure = error
                return kAudioUnitErr_InvalidParameter
            }
        }
    }

    private enum RenderError: LocalizedError {
        case unsupportedFormat
        case invalidDestination
        case notStarted
        case invalidSourceBuffer
        case incompleteOutput
        case engineStatus(AVAudioEngineManualRenderingStatus)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: "Time-pitch rendering could not use the requested audio format."
            case .invalidDestination: "Time-pitch rendering requires one destination sample per frame and channel."
            case .notStarted: "Time-pitch rendering requires an active source range."
            case .invalidSourceBuffer: "The time-pitch engine requested an invalid source buffer."
            case .incompleteOutput: "The time-pitch engine did not return all requested frames."
            case .engineStatus(let status): "Time-pitch rendering failed with engine status \(status.rawValue)."
            }
        }
    }
}
