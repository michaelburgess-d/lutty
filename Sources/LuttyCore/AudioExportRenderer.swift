import AVFoundation
import CoreAudio
import Foundation

/// The PCM one audio track delivers: resolved once and shared by export and loudness analysis, so
/// normalization measures the rate, channel map and limiter that produce the writer's samples.
package struct AudioDeliveryFormat: Equatable, Sendable {
    /// What a loudness analysis depends on besides the edits.
    package struct Key: Hashable, Sendable {
        package let sampleRate: Double
        package let outputChannels: Int
        package let ceilingDB: Double
    }

    package let sampleRate: Double
    package let sourceChannels: Int
    package let outputChannels: Int
    /// The true-peak ceiling of the delivered audio. For AAC it applies to the decoded file.
    package let ceilingDB: Double
    /// The ceiling the limiter holds ahead of the encoder. An AAC codec correction lowers it below `ceilingDB`.
    package var limiterCeilingDB: Double
    /// The source's channel layout, for channel labels and the downmix matrix.
    package let sourceLayout: Data?
    /// The encoder settings, or nil for PCM.
    package let aac: AudioExportConfig.AACEncodeSettings?

    package init(sampleRate: Double, sourceChannels: Int, outputChannels: Int, ceilingDB: Double,
                 sourceLayout: Data?, aac: AudioExportConfig.AACEncodeSettings?) {
        self.sampleRate = sampleRate
        self.sourceChannels = max(1, sourceChannels)
        self.outputChannels = max(1, outputChannels)
        self.ceilingDB = ceilingDB
        limiterCeilingDB = ceilingDB
        self.sourceLayout = sourceLayout
        self.aac = aac
    }

    /// Preview plays the source format, limited to `ceilingDB`.
    package static func preview(of description: CMAudioFormatDescription,
                                ceilingDB: Double = AudioTruePeak.defaultCeilingDB) -> Self? {
        guard let stream = AudioExportConfig.decodedFormat(of: description),
              stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else { return nil }
        return Self(sampleRate: stream.mSampleRate, sourceChannels: Int(stream.mChannelsPerFrame),
                    outputChannels: Int(stream.mChannelsPerFrame), ceilingDB: ceilingDB,
                    sourceLayout: layoutData(of: description), aac: nil)
    }

    package static func layoutData(of description: CMAudioFormatDescription) -> Data? {
        var size = 0
        return CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)
            .flatMap { size > 0 ? Data(bytes: $0, count: size) : nil }
    }

    package var key: Key { Key(sampleRate: sampleRate, outputChannels: outputChannels, ceilingDB: ceilingDB) }

    /// Float32 interleaved PCM at the delivered rate in the source's channel layout. The reader
    /// converts the rate; the renderer maps the channels after the limiter.
    package var decodeSettings: [String: Any] {
        var settings: [String: Any] = AudioEditing.floatPCM
        settings[AVSampleRateKey] = sampleRate
        settings[AVNumberOfChannelsKey] = sourceChannels
        if let sourceLayout { settings[AVChannelLayoutKey] = sourceLayout }
        return settings
    }

    /// Rows of `outputChannels × sourceChannels` gains, or nil when the layout is unchanged.
    /// Downmixes use the headroom-normalised BS.775 matrix; a mono source upmixes to every output
    /// at unity, and other upmixes keep the source channels in order with silent extras.
    package var channelMatrix: [Float]? {
        guard outputChannels != sourceChannels else { return nil }
        if outputChannels < sourceChannels {
            return AudioDownmixer.buildMatrix(sourceChannels: sourceChannels, targetChannels: outputChannels,
                                              channelLayoutData: sourceLayout)
        }
        var matrix = [Float](repeating: 0, count: outputChannels * sourceChannels)
        for output in 0..<outputChannels {
            let input = sourceChannels == 1 ? 0 : output
            if input < sourceChannels { matrix[output * sourceChannels + input] = 1 }
        }
        return matrix
    }

    /// The layout of the delivered channels: the source's when unchanged, otherwise standard mono or stereo.
    package var outputLayout: Data? {
        if outputChannels == sourceChannels { return sourceLayout }
        let tag: AudioChannelLayoutTag
        switch outputChannels {
        case 1: tag = kAudioChannelLayoutTag_Mono
        case 2: tag = kAudioChannelLayoutTag_Stereo
        default: return nil
        }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = tag
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }
}

/// Applies the audio chain to decoded audio at the delivered rate and compensates its latency:
/// the first `latencyFrames` output frames are dropped and the same number are flushed from the
/// chain after the last input, so every sample keeps its source timestamp. The limiter always
/// holds the delivery's ceiling, because a crossfade can raise peaks with neutral edits. Channel
/// mapping happens after the limiter; the downmix matrix is headroom-normalised and cannot raise true peak.
///
/// Input timestamps are followed: a hole shorter than `maximumSilenceFill` is rendered as silence
/// through the chain, a longer one drains the chain and starts a new run at the next timestamp,
/// and input that overlaps audio already rendered is trimmed.
package final class AudioExportRenderer {
    package static let maximumSilenceSeconds = 1.0

    package let delivery: AudioDeliveryFormat
    package let sampleRate: Double
    package let sourceChannels: Int
    package let outputChannels: Int
    package let latencyFrames: Int

    private var processor: AudioProcessor
    private let matrix: [Float]?
    private let formatDescription: CMAudioFormatDescription
    private let maximumSilenceFill: Int
    /// Output frames still owed to the chain's latency in the current run.
    private var framesToDrop: Int
    /// Delivered frame index of the first output frame of the current run.
    private var runStart: Int64?
    private var emittedInRun: Int64 = 0
    /// Delivered frame index the next input buffer should start at.
    private var nextInput: Int64?
    private var finished = false
    private var scratch: [Float] = []
    private var mapped: [Float] = []
    /// Export fails on a voice block that could not render; preview plays the chain's aligned dry signal.
    private let failsOnVoiceError: Bool
    /// When set, each processed block is metered and its reading is kept for `takeReading`.
    package var measuresOutput = false
    private var reading: AudioMeterReading?
    /// Collects the chain's input after the block stages, for `replaying`.
    private var recorder: AudioStageTape.Recorder?
    private var tape: AudioStageTape?
    private var nextStep = 0

    /// `limitsAlways` defaults to `limits`. `stages`, built for the delivery's rate and source
    /// channels, replaces the stages `engines` would build.
    package init(edits: AudioEdits, gain: Double, delivery: AudioDeliveryFormat, channelLabels: [AudioChannelLabel]?,
                 limits: Bool = true, limitsAlways: Bool? = nil, engines: AudioProcessor.Engines = .automatic,
                 stages: AudioProcessorStages? = nil, failsOnVoiceError: Bool = true) throws {
        let sampleRate = delivery.sampleRate
        guard sampleRate.isFinite, sampleRate >= 1, sampleRate <= Double(Int32.max) else {
            throw LuttyError.message("Audio sample rate is out of range.")
        }
        self.delivery = delivery
        self.sampleRate = sampleRate
        self.failsOnVoiceError = failsOnVoiceError
        sourceChannels = delivery.sourceChannels
        outputChannels = delivery.outputChannels
        let chain: AudioProcessor = if let stages {
            AudioProcessor(edits: edits, rate: sampleRate, channels: delivery.sourceChannels,
                           normalizedGain: gain, applyLimiter: limits, limitsAlways: limitsAlways ?? limits,
                           channelLabels: channelLabels, ceilingDB: delivery.limiterCeilingDB, stages: stages)
        } else {
            AudioProcessor(edits: edits, rate: sampleRate, channels: delivery.sourceChannels,
                           normalizedGain: gain, applyLimiter: limits, limitsAlways: limitsAlways ?? limits,
                           channelLabels: channelLabels, ceilingDB: delivery.limiterCeilingDB,
                           engines: engines)
        }
        processor = chain
        latencyFrames = chain.latencyFrames
        framesToDrop = chain.latencyFrames
        matrix = delivery.channelMatrix
        maximumSilenceFill = max(chain.latencyFrames, Int(sampleRate * Self.maximumSilenceSeconds))

        let output = delivery.outputChannels
        var stream = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(output * MemoryLayout<Float>.size), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(output * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(output), mBitsPerChannel: 32, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let status: OSStatus = if let layout = delivery.outputLayout, !layout.isEmpty {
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

    /// A renderer that takes its input from `tape` through `replayNext`, or nil when this chain cannot use it.
    static func replaying(_ tape: AudioStageTape, edits: AudioEdits, gain: Double, delivery: AudioDeliveryFormat,
                          channelLabels: [AudioChannelLabel]?, limits: Bool = true) throws -> AudioExportRenderer? {
        let renderer = try AudioExportRenderer(edits: edits, gain: gain, delivery: delivery, channelLabels: channelLabels,
                                               limits: limits, stages: AudioProcessorStages(replaying: tape.stages))
        guard renderer.maximumSilenceFill == tape.maximumSilenceFill,
              renderer.latencyFrames == tape.drainFrames
                || (tape.ignoresBlockDivision && renderer.latencyFrames < tape.drainFrames) else { return nil }
        renderer.tape = tape
        return renderer
    }

    /// Records this renderer's input into `tapes` as it runs. Call it before the first buffer, and `commitRecording`
    /// after a clean finish. An unlimited chain ends its runs sooner than a limited one, so it records only when the
    /// longer ending is certain to continue the shorter one.
    func record(into tapes: AudioStageTapes, key: AudioStageTape.Key) {
        guard recordedDrainFrames == latencyFrames || processor.ignoresBlockDivision else { return }
        recorder = tapes.recorder(for: key)
    }

    /// The latency of a limited chain with these stages.
    private var recordedDrainFrames: Int {
        processor.recordedStages.latencyFrames + LookAheadLimiter.delayLength(rate: sampleRate)
    }

    func commitRecording() {
        recorder?.commit(stages: processor.recordedStages, drainFrames: recordedDrainFrames,
                         ignoresBlockDivision: processor.ignoresBlockDivision, maximumSilenceFill: maximumSilenceFill)
        recorder = nil
    }

    var isReplaying: Bool { tape != nil }

    /// Runs the tape's next step through the chain. Returns false after the last one.
    func replayNext(into sink: Sink) throws -> Bool {
        guard let tape, nextStep < tape.steps.count else { return false }
        defer { nextStep += 1 }
        switch tape.steps[nextStep] {
        case .start(let start):
            if runStart != nil { processor.reset() }
            framesToDrop = latencyFrames
            runStart = start
            emittedInRun = 0
        case .frames(let samples):
            try replay(samples, from: 0, frames: samples.count / sourceChannels, into: sink)
        case .drain(let samples):
            for offset in stride(from: 0, to: latencyFrames, by: Self.drainChunk) {
                try replay(samples, from: offset, frames: min(Self.drainChunk, latencyFrames - offset), into: sink)
            }
        }
        return true
    }

    /// The buffers of the tape's next step, or nil after the last one.
    func replayNext() throws -> [CMSampleBuffer]? {
        var result: [CMSampleBuffer] = []
        let hasStep = try replayNext(into: { result.append(try self.package($0, at: $1)) })
        return hasStep ? result : nil
    }

    private func replay(_ samples: [Float], from offset: Int, frames: Int, into sink: Sink) throws {
        let count = frames * sourceChannels
        guard count > 0 else { return }
        if scratch.count < count { scratch = [Float](repeating: 0, count: count) }
        scratch.withUnsafeMutableBufferPointer { destination in
            samples.withUnsafeBufferPointer { source in
                destination.baseAddress!.update(from: source.baseAddress! + offset * sourceChannels, count: count)
            }
        }
        try processScratch(frames: frames, into: sink)
    }

    package var usesNeuralDenoise: Bool { processor.usesNeuralDenoise }
    package var usesVoiceIsolation: Bool { processor.usesVoiceIsolation }
    package var voiceFailures: Int { processor.voiceFailures }

    /// Clears the chain and the latency accounting so the next input starts a new run.
    package func restart() {
        processor.reset()
        framesToDrop = latencyFrames
        runStart = nil
        emittedInRun = 0
        nextInput = nil
        finished = false
        reading = nil
    }

    /// Changes the parameters smoothly without resetting the chain.
    package func update(edits: AudioEdits, gain: Double, limitsAlways: Bool? = nil) {
        processor.update(edits: edits, normalizedGain: gain, limitsAlways: limitsAlways)
    }

    /// The meter reading of the block processed most recently, once.
    package func takeReading() -> AudioMeterReading? {
        defer { reading = nil }
        return reading
    }

    /// BS.1770 channel weights of the delivered layout.
    package var outputWeights: [Double] {
        guard let layout = delivery.outputLayout, !layout.isEmpty else {
            return AudioLoudnessMeter.defaultWeights(for: outputChannels)
        }
        return layout.withUnsafeBytes { AudioLoudnessMeter.weights(layout: $0, channelCount: outputChannels) }
    }

    /// Delivered output: interleaved frames in the output layout and the delivered frame index of the first.
    package typealias Sink = (UnsafeBufferPointer<Float>, Int64) throws -> Void

    /// Processes one decoded Float32 buffer at the delivered rate with the source's channels.
    package func render(_ sample: CMSampleBuffer, into sink: Sink) throws {
        let frames = sample.numSamples
        guard frames > 0, !finished else { return }
        let start = Self.frameIndex(of: sample.presentationTimeStamp, rate: sampleRate) ?? nextInput ?? 0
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
        try push(frames: frames, at: start, into: sink)
    }

    /// Processes interleaved Float32 frames that start at delivered frame `start`.
    package func render(_ samples: UnsafeBufferPointer<Float>, at start: Int64, into sink: Sink) throws {
        let frames = samples.count / sourceChannels
        guard frames > 0, !finished else { return }
        if scratch.count < frames * sourceChannels { scratch = [Float](repeating: 0, count: frames * sourceChannels) }
        scratch.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: samples.baseAddress!, count: frames * sourceChannels) }
        try push(frames: frames, at: start, into: sink)
    }

    /// Convenience for the writer: packages the delivered audio as sample buffers.
    package func render(_ sample: CMSampleBuffer) throws -> [CMSampleBuffer] {
        var result: [CMSampleBuffer] = []
        try render(sample) { result.append(try self.package($0, at: $1)) }
        return result
    }

    /// Flushes the chain's delayed tail after the decoder finished cleanly. Later calls do nothing.
    package func finish(into sink: Sink) throws {
        guard !finished else { return }
        finished = true
        guard runStart != nil else { return }
        try drain(into: sink)
    }

    package func finish() throws -> [CMSampleBuffer] {
        var result: [CMSampleBuffer] = []
        try finish { result.append(try self.package($0, at: $1)) }
        return result
    }

    /// The `scratch` holds `frames` interleaved input frames that start at delivered frame `start`.
    private func push(frames: Int, at start: Int64, into sink: Sink) throws {
        var offset = 0
        if let expected = nextInput {
            if start > expected {
                let hole = Int(start - expected)
                if hole <= maximumSilenceFill {
                    try renderSilence(frames: hole, into: sink)
                } else {
                    // Close this run with its tail, then begin a new one at the later timestamp.
                    try drain(into: sink)
                    processor.reset()
                    framesToDrop = latencyFrames
                    runStart = start
                    emittedInRun = 0
                    recorder?.start(at: start)
                }
            } else if start < expected {
                // Audio already rendered keeps its place; drop the overlapping frames.
                offset = Int(min(Int64(frames), expected - start))
            }
        } else {
            runStart = start
            recorder?.start(at: start)
        }
        let count = frames - offset
        nextInput = max(nextInput ?? start, start + Int64(frames))
        guard count > 0 else { return }
        if offset > 0 {
            let channels = sourceChannels
            scratch.withUnsafeMutableBufferPointer { buffer in
                let base = buffer.baseAddress!
                base.update(from: base + offset * channels, count: count * channels)
            }
        }
        try processScratch(frames: count, into: sink)
    }

    private func renderSilence(frames: Int, into sink: Sink) throws {
        var remaining = frames
        let saved = scratch
        defer { scratch = saved }
        let chunk = 4_096
        if scratch.count < chunk * sourceChannels { scratch = [Float](repeating: 0, count: chunk * sourceChannels) }
        while remaining > 0 {
            let count = min(chunk, remaining)
            for index in 0..<(count * sourceChannels) { scratch[index] = 0 }
            try processScratch(frames: count, into: sink)
            remaining -= count
        }
    }

    /// Pushes the chain's latency of silence so the run's last frames emerge.
    private func drain(into sink: Sink) throws {
        guard runStart != nil else { return }
        recorder?.beginDrain()
        defer { recordRestOfDrain() }
        guard latencyFrames > 0 else { return }
        let saved = scratch
        defer { scratch = saved }
        var remaining = latencyFrames
        let chunk = Self.drainChunk
        if scratch.count < chunk * sourceChannels { scratch = [Float](repeating: 0, count: chunk * sourceChannels) }
        while remaining > 0 {
            let count = min(chunk, remaining)
            for index in 0..<(count * sourceChannels) { scratch[index] = 0 }
            try processScratch(frames: count, into: sink)
            remaining -= count
        }
    }

    private static let drainChunk = 4_096

    /// Extends the recorded silence from this chain's latency to a limited chain's.
    private func recordRestOfDrain() {
        guard let recorder else { return }
        let frames = recordedDrainFrames - latencyFrames
        let channels = sourceChannels
        if processor.rendersStages {
            processor.flushStages(frames: frames) { block, count in
                recorder.append(planar: block, stride: AudioProcessorStages.blockFrames, frames: count, channels: channels)
            }
        } else {
            recorder.appendSilence(samples: frames * channels)
        }
        recorder.endDrain()
    }

    private func processScratch(frames: Int, into sink: Sink) throws {
        let channels = sourceChannels
        if let recorder, !processor.rendersStages {
            scratch.withUnsafeBufferPointer {
                recorder.append(interleaved: UnsafeBufferPointer(rebasing: $0[0..<(frames * channels)]))
            }
        }
        scratch.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                                      mDataByteSize: UInt32(frames * channels * MemoryLayout<Float>.size),
                                      mData: raw.baseAddress)
            )
            withUnsafeMutablePointer(to: &list) {
                let buffers = UnsafeMutableAudioBufferListPointer($0)
                if let recorder, processor.rendersStages {
                    processor.process(buffers, frames: frames) { block, count in
                        recorder.append(planar: block, stride: AudioProcessorStages.blockFrames, frames: count,
                                        channels: channels)
                    }
                } else if measuresOutput {
                    reading = processor.processWithMeter(buffers, frames: frames, timestamp: 0)
                } else {
                    processor.process(buffers, frames: frames)
                }
            }
        }
        recorder?.endBlock()
        if failsOnVoiceError, processor.voiceFailures > 0 {
            throw LuttyError.message("Voice isolation failed while rendering audio.")
        }
        try emit(frames: frames, into: sink)
    }

    /// Drops frames still owed to the latency, maps the channels and hands the rest to `sink`.
    private func emit(frames: Int, into sink: Sink) throws {
        let skip = min(frames, framesToDrop)
        framesToDrop -= skip
        let count = frames - skip
        guard count > 0, let runStart else { return }
        let channels = sourceChannels
        let output = outputChannels
        let start = runStart + emittedInRun
        emittedInRun += Int64(count)
        if let matrix {
            if mapped.count < count * output { mapped = [Float](repeating: 0, count: count * output) }
            scratch.withUnsafeBufferPointer { source in
                let base = source.baseAddress! + skip * channels
                for frame in 0..<count {
                    for target in 0..<output {
                        var sum: Float = 0
                        let row = target * channels
                        for channel in 0..<channels { sum += matrix[row + channel] * base[frame * channels + channel] }
                        mapped[frame * output + target] = sum
                    }
                }
            }
            try mapped.withUnsafeBufferPointer { try sink(UnsafeBufferPointer(rebasing: $0[0..<(count * output)]), start) }
        } else {
            try scratch.withUnsafeBufferPointer {
                try sink(UnsafeBufferPointer(rebasing: $0[(skip * channels)..<((skip + count) * channels)]), start)
            }
        }
    }

    private func package(_ samples: UnsafeBufferPointer<Float>, at start: Int64) throws -> CMSampleBuffer {
        try Self.packagePCM(
            samples,
            formatDescription: formatDescription,
            channels: outputChannels,
            presentationTimeStamp: AudioEditing.time(ofFrame: start, rate: sampleRate)
        )
    }

    package static func packagePCM(
        _ samples: UnsafeBufferPointer<Float>,
        formatDescription: CMAudioFormatDescription,
        channels: Int,
        presentationTimeStamp: CMTime
    ) throws -> CMSampleBuffer {
        let count = samples.count / max(1, channels)
        let byteCount = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else {
            throw LuttyError.message("Could not allocate processed audio.")
        }
        guard let base = samples.baseAddress,
              CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0,
                                            dataLength: byteCount) == kCMBlockBufferNoErr else {
            throw LuttyError.message("Could not access processed audio.")
        }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDescription,
            sampleCount: count, presentationTimeStamp: presentationTimeStamp,
            packetDescriptions: nil, sampleBufferOut: &sample
        ) == noErr, let sample else {
            throw LuttyError.message("Could not package processed audio.")
        }
        return sample
    }

    /// The delivered frame a timestamp falls on, rounded to the nearest frame.
    package static func frameIndex(of time: CMTime, rate: Double) -> Int64? {
        guard time.isNumeric, rate > 0 else { return nil }
        let scale = CMTimeScale(rate.rounded())
        if Double(scale) == rate {
            return CMTimeConvertScale(time, timescale: scale, method: .roundHalfAwayFromZero).value
        }
        return Int64((time.seconds * rate).rounded())
    }
}
