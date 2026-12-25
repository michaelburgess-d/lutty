@preconcurrency import AVFoundation
import AudioToolbox
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Decode one track at its native rate and layout, without the reader's audio mix and rate conversion.
private final class UnifyNativePCMReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(asset: AVAsset, track: AVAssetTrack, timeRange: CMTimeRange) throws {
        try Task.checkCancellation()
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up audio decoding.") }
        reader.add(output)
        // Give the decoder room for the packet straddling the end of the requested range.
        // The stream clips converted PCM to that endpoint.
        let padding = CMTime(value: 1, timescale: 10)
        reader.timeRange = CMTimeRange(start: timeRange.start, duration: timeRange.duration + padding)
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start audio decoding.") }
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    func next() throws -> CMSampleBuffer? {
        while true {
            try Task.checkCancellation()
            let sample = output.copyNextSampleBuffer()
            try Task.checkCancellation()
            guard let sample else {
                if reader.status == .failed { throw reader.error ?? LuttyError.message("Audio decoding stopped.") }
                return nil
            }
            if sample.numSamples > 0 { return sample }
        }
    }
}

private struct PCMBlock {
    let samples: [Float]
    let start: Int

    func end(channels: Int) -> Int { start + samples.count / channels }
}

/// Converts one continuous run at a time and tags the output with its target-rate sample position.
private final class UnifyPCMVoice {
    private let reader: UnifyNativePCMReader
    private let rate: Double
    private let channels: Int
    private var converter: UnifyResampler?
    private var sourceFormat: AVAudioFormat?
    private var sourceEnd = 0
    private var sourceSamples: [Float] = []
    private var sourceOffset = 0
    private var outputFrame = 0
    private var pending: CMSampleBuffer?
    private var finished = false
    /// This track's own ramps at the edited timeline's cuts and gaps, applied before tracks are summed.
    private let fades: [AudioEditing.BoundaryFade]
    private let levels: ShotLevelGain

    init(asset: AVAsset, track: AVAssetTrack, rate: Double, channels: Int,
         timeRange: CMTimeRange, fades: [AudioEditing.BoundaryFade], levels: ShotLevels) throws {
        reader = try UnifyNativePCMReader(asset: asset, track: track, timeRange: timeRange)
        self.rate = rate
        self.channels = channels
        self.fades = fades
        self.levels = ShotLevelGain(levels, rate: rate)
    }

    func next() throws -> PCMBlock? {
        while !finished {
            if let block = try autoreleasepool(invoking: readBlock) { return block }
        }
        return nil
    }

    private func readBlock() throws -> PCMBlock? {
        // Keep the converter's input frame counts independent of the decoder's buffer boundaries.
        if let sourceFormat {
            let count = 4_096 * Int(sourceFormat.channelCount)
            if sourceSamples.count - sourceOffset >= count {
                let end = sourceOffset + count
                let block = try convert(Array(sourceSamples[sourceOffset..<end]))
                sourceOffset = end
                return block
            }
        }
        let sample = try pending ?? reader.next()
        pending = nil
        guard let sample else {
            finished = true
            return try finishRun()
        }
        guard let description = sample.formatDescription else {
            throw LuttyError.message("Could not identify decoded PCM.")
        }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let sourceChannels = Int(format.channelCount)
        let time = sample.presentationTimeStamp.seconds
        guard let sourceFrame = Int(exactly: (time * format.sampleRate).rounded()),
              let targetFrame = Int(exactly: (time * rate).rounded()) else {
            throw LuttyError.message("Audio decoding returned invalid timing.")
        }
        if let sourceFormat, sourceFormat != format || abs(sourceFrame - sourceEnd) > 1 {
            pending = sample
            return try finishRun()
        }
        if sourceFormat == nil {
            sourceFormat = format
            sourceEnd = sourceFrame
            outputFrame = targetFrame
            converter = try UnifyResampler(input: format, to: rate, channels: channels)
        }
        let samples: [Float] = try sample.withAudioBufferList { buffers, _ in
            guard let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self)
            else { return [] }
            let count = min(sample.numSamples * sourceChannels, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            return Array(UnsafeBufferPointer(start: data, count: count))
        }
        sourceEnd += samples.count / sourceChannels
        if sourceOffset > 0 {
            sourceSamples.removeFirst(sourceOffset)
            sourceOffset = 0
        }
        sourceSamples.append(contentsOf: samples)
        return nil
    }

    private func convert(_ samples: [Float]) throws -> PCMBlock? {
        guard let converted = try converter?.convert(samples), !converted.isEmpty else { return nil }
        let block = faded(PCMBlock(samples: converted, start: outputFrame))
        outputFrame = block.end(channels: channels)
        return block
    }

    /// Ramp this track at its cuts and set its shots' volumes on the target clock. Each track carries its own edits: a track that starts
    /// late or ends early has joins its neighbours lack, and a shared ramp would miss them or dip the others.
    private func faded(_ block: PCMBlock) -> PCMBlock {
        guard !fades.isEmpty || levels.isActive, let scale = CMTimeScale(exactly: rate) else { return block }
        var samples = block.samples
        let frames = samples.count / channels
        let start = CMTime(value: CMTimeValue(block.start), timescale: scale)
        let fades = fades
        let levels = levels
        let channels = channels
        let rate = rate
        samples.withUnsafeMutableBytes { data in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(channels), mDataByteSize: UInt32(data.count), mData: data.baseAddress))
            withUnsafeMutablePointer(to: &buffers) {
                AudioEditing.applyBoundaryFades(fades, to: UnsafeMutableAudioBufferListPointer($0), frames: frames,
                                                start: start, rate: rate)
            }
            levels.apply(to: data.assumingMemoryBound(to: Float.self).baseAddress!, channels: channels, frames: frames,
                         start: Int64(block.start))
        }
        return PCMBlock(samples: samples, start: block.start)
    }

    private func finishRun() throws -> PCMBlock? {
        defer {
            converter = nil
            sourceFormat = nil
            sourceSamples.removeAll(keepingCapacity: true)
            sourceOffset = 0
        }
        guard let converter else { return nil }
        let head = try converter.convert(Array(sourceSamples[sourceOffset...]))
        let tail = try converter.finish()
        let samples = head + tail
        return samples.isEmpty ? nil : faded(PCMBlock(samples: samples, start: outputFrame))
    }
}

/// Streams bounded blocks on one common sample clock, adding tracks in asset order.
final class UnifyPCMStream {
    private let rate: Double
    private let channels: Int
    private let voices: [UnifyPCMVoice]
    private let endFrame: Int?
    private var pending: [PCMBlock?]
    private var finished: [Bool]
    private var cursor: Int

    /// Track timing gives the exact audio endpoint when a container reports an approximate asset duration.
    static func fullRange(tracks: [AVAssetTrack], fallback: CMTime,
                          isolation: isolated (any Actor)? = #isolation) async throws -> CMTimeRange {
        var end = CMTime.zero
        for track in tracks {
            try Task.checkCancellation()
            let range = try await track.load(.timeRange)
            if range.end.isNumeric { end = max(end, range.end) }
        }
        return CMTimeRange(start: .zero, duration: end > .zero ? end : fallback)
    }

    /// `fades` holds each track's boundary ramps, in track order; leave it empty for none. `levels` sets the volume of
    /// each shot in every track.
    init(asset: AVAsset, tracks: [AVAssetTrack], rate: Double, channels: Int, timeRange: CMTimeRange,
         fades: [[AudioEditing.BoundaryFade]] = [], levels: ShotLevels = .none) throws {
        self.rate = rate
        self.channels = channels
        endFrame = Int(exactly: (timeRange.end.seconds * rate).rounded())
        cursor = Int(exactly: (timeRange.start.seconds * rate).rounded()) ?? 0
        voices = try tracks.indices.map { index in
            try UnifyPCMVoice(asset: asset, track: tracks[index], rate: rate, channels: channels, timeRange: timeRange,
                              fades: fades.indices.contains(index) ? fades[index] : [], levels: levels)
        }
        pending = Array(repeating: nil, count: voices.count)
        finished = Array(repeating: false, count: voices.count)
    }

    func next() throws -> (samples: [Float], start: Double)? {
        if let endFrame, cursor >= endFrame { return nil }

        func load(_ index: Int) throws {
            pending[index] = try voices[index].next()
            finished[index] = pending[index] == nil
        }

        for index in voices.indices where pending[index] == nil && !finished[index] { try load(index) }
        guard pending.contains(where: { $0 != nil }) else { return nil }
        let start = cursor
        let limit = min(start + 4_096, endFrame ?? Int.max)
        var end = start
        var samples = [Float](repeating: 0, count: max(0, limit - start) * channels)
        for index in voices.indices {
            while let block = pending[index] {
                try Task.checkCancellation()
                let blockEnd = block.end(channels: channels)
                end = max(end, min(limit, blockEnd))
                let lower = max(start, block.start)
                let upper = min(limit, blockEnd)
                if lower < upper {
                    let input = (lower - block.start) * channels
                    let output = (lower - start) * channels
                    for offset in 0..<((upper - lower) * channels) {
                        samples[output + offset] += block.samples[input + offset]
                    }
                }
                if blockEnd > limit { break }
                try load(index)
            }
        }
        cursor = end
        guard end > start else { return nil }
        if end < limit { samples.removeLast((limit - end) * channels) }
        return (samples, Double(start) / rate)
    }
}

/// Streams interleaved float PCM through one AVAudioConverter, every sample in order with nothing dropped or repeated, so
/// the output depends on the samples alone, never on how the decoder happened to split them into chunks.
final class UnifyResampler {
    private let converter: AVAudioConverter?
    private let input: AVAudioFormat
    private let sourceChannels: Int
    private let mixMatrix: [Float]?
    private let channels: Int

    convenience init(from source: Double, to target: Double, channels: Int = 1) throws {
        guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source,
                                        channels: AVAudioChannelCount(channels), interleaved: channels > 1) else {
            throw LuttyError.message("Could not set up audio resampling.")
        }
        try self.init(input: input, to: target, channels: channels)
    }

    init(input source: AVAudioFormat, to target: Double, channels: Int) throws {
        sourceChannels = Int(source.channelCount)
        self.channels = channels
        mixMatrix = sourceChannels > 2 && channels <= 2 ? Self.mixMatrix(for: source, channels: channels) : nil
        if sourceChannels != channels, sourceChannels <= 2 || mixMatrix != nil {
            guard let remapped = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source.sampleRate,
                                              channels: AVAudioChannelCount(channels), interleaved: channels > 1) else {
                throw LuttyError.message("Could not set up audio resampling.")
            }
            input = remapped
        } else {
            input = source
        }
        guard input.sampleRate != target || input.channelCount != channels else {
            converter = nil
            return
        }
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: target,
                                         channels: AVAudioChannelCount(channels), interleaved: channels > 1),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw LuttyError.message("Could not set up audio resampling.")
        }
        converter.downmix = true
        self.converter = converter
    }

    func convert(_ source: [Float]) throws -> [Float] {
        // Match the reader mix's mono duplication and equal-power stereo fold-down.
        let samples: [Float]
        switch (sourceChannels, channels) {
        case (1, 2):
            var stereo = [Float](repeating: 0, count: source.count * 2)
            for index in source.indices {
                stereo[2 * index] = source[index]
                stereo[2 * index + 1] = source[index]
            }
            samples = stereo
        case (2, 1):
            let gain = Float(0.7071067811865476)
            var mono = [Float](repeating: 0, count: source.count / 2)
            for index in mono.indices {
                mono[index] = source[2 * index] * gain + source[2 * index + 1] * gain
            }
            samples = mono
        default:
            if let mixMatrix {
                var mixed = [Float](repeating: 0, count: source.count / sourceChannels * channels)
                for frame in 0..<(source.count / sourceChannels) {
                    for inputChannel in 0..<sourceChannels {
                        let value = source[frame * sourceChannels + inputChannel]
                        for outputChannel in 0..<channels {
                            let gain = mixMatrix[inputChannel * channels + outputChannel]
                            mixed[frame * channels + outputChannel] += value * gain
                        }
                    }
                }
                samples = mixed
            } else {
                samples = source
            }
        }
        guard let converter else { return samples }
        guard !samples.isEmpty else { return [] }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count / Int(input.channelCount))),
              let channel = buffer.floatChannelData?[0] else {
            throw LuttyError.message("Could not resample the audio.")
        }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count / Int(input.channelCount))
        var pending: AVAudioPCMBuffer? = buffer
        return try drain(converter) { status in
            defer { pending = nil }
            status.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
    }

    /// Use the platform's equal-power channel matrix for known surround layouts.
    private static func mixMatrix(for source: AVAudioFormat, channels: Int) -> [Float]? {
        let tag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        guard let input = source.channelLayout, let output = AVAudioChannelLayout(layoutTag: tag) else { return nil }
        let layouts = [input.layout, output.layout]
        var matrix = [Float](repeating: 0, count: Int(source.channelCount) * channels)
        let size = UInt32(matrix.count * MemoryLayout<Float>.size)
        var written = size
        let status = withExtendedLifetime((input, output)) {
            layouts.withUnsafeBytes { layouts in
                matrix.withUnsafeMutableBytes { coefficients in
                    AudioFormatGetProperty(kAudioFormatProperty_MatrixMixMap, UInt32(layouts.count), layouts.baseAddress!,
                                           &written, coefficients.baseAddress!)
                }
            }
        }
        return status == noErr && written == size ? matrix : nil
    }

    /// Flushes the converter's filter tail once the input has ended.
    func finish() throws -> [Float] {
        guard let converter else { return [] }
        return try drain(converter) { status in
            status.pointee = .endOfStream
            return nil
        }
    }

    private func drain(_ converter: AVAudioConverter,
                       input: @escaping (UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer?) throws -> [Float] {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4_096),
              let channel = buffer.floatChannelData?[0] else {
            throw LuttyError.message("Could not resample the audio.")
        }
        var result: [Float] = []
        while true {
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, status in input(status) }
            result.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength) * channels))
            switch status {
            case .haveData: continue
            case .inputRanDry, .endOfStream: return result
            case .error: throw error ?? LuttyError.message("Could not resample the audio.")
            @unknown default: throw LuttyError.message("Could not resample the audio.")
            }
        }
    }
}

