import AVFoundation
import Foundation

/// Applies the audio chain to decoded export audio after sample-rate conversion and compensates
/// its latency: the first `latencyFrames` output frames are dropped and the same number are
/// flushed from the chain after the last input, so every sample keeps its source timestamp.
/// Downmixing happens after the limiter; its headroom-normalised matrix cannot raise true peak.
final class AudioExportRenderer {
    let sampleRate: Double
    let sourceChannels: Int
    let outputChannels: Int
    let latencyFrames: Int

    private var processor: AudioProcessor
    private let matrix: [Float]?
    private let formatDescription: CMAudioFormatDescription
    private let timeScale: CMTimeScale
    private var framesToDrop: Int
    private var firstFrame: Int64?
    private var emitted: Int64 = 0
    private var finished = false
    private var scratch: [Float] = []

    /// `downmixer` maps `sourceChannels` to its target layout; `layoutData` describes the output
    /// channels when they are unchanged.
    init(edits: AudioEdits, gain: Double, sampleRate: Double, sourceChannels: Int,
         channelLabels: [AudioChannelLabel]?, ceilingDB: Double, downmixer: AudioDownmixer?,
         layoutData: Data?, engines: AudioProcessor.Engines = .automatic) throws {
        guard sampleRate.isFinite, sampleRate >= 1, sampleRate <= Double(Int32.max) else {
            throw LuttyError.message("Audio sample rate is out of range.")
        }
        let channels = max(1, sourceChannels)
        self.sampleRate = sampleRate
        self.sourceChannels = channels
        let chain = AudioProcessor(edits: edits, rate: sampleRate, channels: channels, normalizedGain: gain,
                                   applyLimiter: true, channelLabels: channelLabels, ceilingDB: ceilingDB,
                                   engines: engines)
        let resolvedMatrix: [Float]?
        let resolvedOutputs: Int
        if let downmixer, downmixer.sourceChannels == channels, downmixer.targetChannels < channels {
            resolvedMatrix = downmixer.matrix
            resolvedOutputs = downmixer.targetChannels
        } else {
            resolvedMatrix = nil
            resolvedOutputs = channels
        }
        processor = chain
        latencyFrames = chain.latencyFrames
        framesToDrop = chain.latencyFrames
        matrix = resolvedMatrix
        outputChannels = resolvedOutputs
        timeScale = CMTimeScale(sampleRate.rounded())

        var stream = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(resolvedOutputs * MemoryLayout<Float>.size), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(resolvedOutputs * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(resolvedOutputs), mBitsPerChannel: 32, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let layout = resolvedMatrix == nil ? layoutData : nil
        let status: OSStatus = if let layout, !layout.isEmpty {
            layout.withUnsafeBytes { bytes in
                CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault, asbd: &stream, layoutSize: bytes.count,
                    layout: bytes.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self),
                    magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
            }
        } else {
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &stream, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        }
        guard status == noErr, let description else {
            throw LuttyError.message("Could not describe processed audio.")
        }
        formatDescription = description
    }

    var usesNeuralDenoise: Bool { processor.usesNeuralDenoise }
    var usesVoiceIsolation: Bool { processor.usesVoiceIsolation }

    /// Processes one decoded Float32 buffer at `sampleRate` with `sourceChannels`. Returns nil
    /// while the chain's latency is still being absorbed.
    func render(_ sample: CMSampleBuffer) throws -> CMSampleBuffer? {
        let frames = sample.numSamples
        guard frames > 0 else { return nil }
        if firstFrame == nil {
            let start = sample.presentationTimeStamp
            firstFrame = start.isNumeric ? Int64((start.seconds * sampleRate).rounded()) : 0
        }
        let channels = sourceChannels
        if scratch.count < frames * channels { scratch = [Float](repeating: 0, count: frames * channels) }
        try sample.withAudioBufferList { buffers, _ in
            guard let first = buffers.first else { throw LuttyError.message("Decoded audio has no sample data.") }
            if buffers.count == 1, Int(first.mNumberChannels) == channels,
               let data = first.mData?.assumingMemoryBound(to: Float.self),
               Int(first.mDataByteSize) >= frames * channels * MemoryLayout<Float>.size {
                scratch.withUnsafeMutableBufferPointer { destination in
                    destination.baseAddress!.update(from: data, count: frames * channels)
                }
            } else if buffers.count >= channels {
                for channel in 0..<channels {
                    guard let data = buffers[channel].mData?.assumingMemoryBound(to: Float.self),
                          Int(buffers[channel].mDataByteSize) >= frames * MemoryLayout<Float>.size else {
                        throw LuttyError.message("Decoded audio does not match its channel layout.")
                    }
                    for frame in 0..<frames { scratch[frame * channels + channel] = data[frame] }
                }
            } else {
                throw LuttyError.message("Decoded audio does not match its channel layout.")
            }
        }
        processScratch(frames: frames)
        return try emit(frames: frames)
    }

    /// Flushes the chain's delayed tail once the decoder has finished.
    func finish() throws -> CMSampleBuffer? {
        guard !finished, firstFrame != nil, latencyFrames > 0 else {
            finished = true
            return nil
        }
        finished = true
        let frames = latencyFrames
        let channels = sourceChannels
        if scratch.count < frames * channels { scratch = [Float](repeating: 0, count: frames * channels) }
        for index in 0..<(frames * channels) { scratch[index] = 0 }
        processScratch(frames: frames)
        return try emit(frames: frames)
    }

    private func processScratch(frames: Int) {
        let channels = sourceChannels
        scratch.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                                      mDataByteSize: UInt32(frames * channels * MemoryLayout<Float>.size),
                                      mData: raw.baseAddress)
            )
            withUnsafeMutablePointer(to: &list) {
                processor.process(UnsafeMutableAudioBufferListPointer($0), frames: frames)
            }
        }
    }

    /// Drops frames still owed to the latency, then packages the rest with contiguous timestamps.
    private func emit(frames: Int) throws -> CMSampleBuffer? {
        let skip = min(frames, framesToDrop)
        framesToDrop -= skip
        let count = frames - skip
        guard count > 0, let firstFrame else { return nil }
        let channels = sourceChannels
        let output = outputChannels
        let byteCount = count * output * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else {
            throw LuttyError.message("Could not allocate processed audio.")
        }
        var pointer: UnsafeMutablePointer<Int8>?
        var length = 0
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length, totalLengthOut: nil,
                                          dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, length >= byteCount else {
            throw LuttyError.message("Could not access processed audio.")
        }
        let destination = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: Float.self)
        scratch.withUnsafeBufferPointer { source in
            let base = source.baseAddress! + skip * channels
            if let matrix {
                for frame in 0..<count {
                    for target in 0..<output {
                        var sum: Float = 0
                        let row = target * channels
                        for channel in 0..<channels { sum += matrix[row + channel] * base[frame * channels + channel] }
                        destination[frame * output + target] = sum
                    }
                }
            } else {
                destination.update(from: base, count: count * channels)
            }
        }
        let time = CMTime(value: CMTimeValue(firstFrame + emitted), timescale: timeScale)
        emitted += Int64(count)
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDescription,
            sampleCount: count, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample
        ) == noErr, let sample else {
            throw LuttyError.message("Could not package processed audio.")
        }
        return sample
    }
}
