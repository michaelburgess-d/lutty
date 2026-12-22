import Accelerate
import AVFoundation
import Foundation
import Testing
import LuttyCore

/// Decoded audio with the format the file actually carries.
public struct DecodedAudio: Sendable {
    public let samples: [Float]
    public let channels: Int
    public let rate: Double
    /// The stored format of the track, such as AAC, HE-AAC or LPCM.
    public let formatID: AudioFormatID
    public let storedRate: Double
    public let storedChannels: Int

    public var frames: Int { samples.count / max(1, channels) }

    public func channel(_ index: Int) -> [Float] {
        stride(from: index, to: samples.count, by: channels).map { samples[$0] }
    }
}

/// Decodes the first audio track to interleaved Float32 at its decoded rate, placing every buffer
/// by its timestamp in that rate. Holes become silence.
public func decodeAudio(_ url: URL) async throws -> DecodedAudio {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let description = try #require(try await track.load(.formatDescriptions).first)
    // HE-AAC in MP4 is signalled as AAC; its richest decodable format names the SBR layer.
    let stored = try #require(AudioExportConfig.decodedFormat(of: description))
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
    reader.add(output)
    try #require(reader.startReading())
    var result: [Float] = []
    var channels = 0
    var rate = 0.0
    while let sample = output.copyNextSampleBuffer() {
        let format = try #require(sample.formatDescription.flatMap {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee
        })
        channels = Int(format.mChannelsPerFrame)
        rate = format.mSampleRate
        try sample.withAudioBufferList { buffers, _ in
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let frames = min(sample.numSamples, Int(first.mDataByteSize) / (channels * 4))
            let start = Int((sample.presentationTimeStamp.seconds * rate).rounded())
            let have = result.count / channels
            if start > have { result.append(contentsOf: repeatElement(0, count: (start - have) * channels)) }
            let overlap = max(0, result.count / channels - start)
            if frames > overlap {
                result.append(contentsOf: UnsafeBufferPointer(start: data + overlap * channels,
                                                              count: (frames - overlap) * channels))
            }
        }
    }
    if let error = reader.error { throw error }
    return DecodedAudio(samples: result, channels: max(1, channels), rate: rate, formatID: stored.mFormatID,
                        storedRate: stored.mSampleRate, storedChannels: Int(stored.mChannelsPerFrame))
}

/// An independent true-peak reading: 8× oversampling with a Blackman–Harris windowed sinc spanning
/// 32 input samples, evaluated per channel with vDSP. Unlike BS.1770 Annex 2 (4×, 48 taps) it reads
/// inter-sample peaks between the Annex 2 phases.
public func referenceTruePeakDB(_ samples: [Float], channels: Int) -> Double {
    let factor = 8
    let half = 16
    let taps = 2 * half
    var phases: [[Float]] = []
    for phase in 0..<factor {
        let offset = Double(phase) / Double(factor)
        var kernel = (0..<taps).map { index -> Double in
            let x = Double(index - half + 1) - offset
            let sinc = x == 0 ? 1 : sin(.pi * x) / (.pi * x)
            let position = (Double(index) + 1 - offset) / Double(taps)
            let window = 0.35875 - 0.48829 * cos(2 * .pi * position) + 0.14128 * cos(4 * .pi * position)
                - 0.01168 * cos(6 * .pi * position)
            return sinc * window
        }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        // vDSP_conv correlates, so store the kernel reversed.
        phases.append(kernel.reversed().map(Float.init))
    }
    var peak: Float = 0
    for channel in 0..<channels {
        let lane = stride(from: channel, to: samples.count, by: channels).map { samples[$0] }
        let padded = [Float](repeating: 0, count: taps) + lane + [Float](repeating: 0, count: taps)
        let count = padded.count - taps + 1
        var output = [Float](repeating: 0, count: count)
        for kernel in phases {
            vDSP_conv(padded, 1, kernel, 1, &output, 1, vDSP_Length(count), vDSP_Length(taps))
            var maximum: Float = 0
            vDSP_maxmgv(output, 1, &maximum, vDSP_Length(count))
            peak = max(peak, maximum)
        }
        var raw: Float = 0
        vDSP_maxmgv(lane, 1, &raw, vDSP_Length(lane.count))
        peak = max(peak, raw)
    }
    return peak > 0 ? 20 * log10(Double(peak)) : -.infinity
}

/// Integrated loudness from the shipping meter, or `nil` for silence.
package func integratedLUFS(_ samples: [Float], channels: Int = 1, rate: Double = 48_000) -> Double? {
    var meter = AudioLoudnessMeter(rate: rate, channels: channels)
    samples.withUnsafeBufferPointer { meter.append($0.baseAddress, frames: samples.count / channels, channels: channels) }
    return meter.integratedLUFS
}

/// Loudness of steady 997 Hz tones from their mean squares. BS.1770 calibrates K-weighting so a
/// full-scale 997 Hz sine in one channel reads −3.01 LUFS, so L = 10·log10(Σ Gᵢ·msᵢ).
public func referenceToneLUFS(_ audio: DecodedAudio, weights: [Double], frames range: Range<Int>) -> Double {
    var sum = 0.0
    for channel in 0..<audio.channels {
        let lane = audio.channel(channel)
        let slice = lane[range.clamped(to: 0..<lane.count)]
        let meanSquare = slice.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, slice.count))
        sum += (channel < weights.count ? weights[channel] : 1) * meanSquare
    }
    return 10 * log10(sum)
}

/// A movie with a 64×36 picture, white unless `colorForFrame` says otherwise, and Float32 audio from `sample(frame, channel)`, in `channelLayout`
/// when given, otherwise in `layoutTag` or a default layout for the channel count.
public func makeAudioClip(in directory: URL, name: String, rate: Double = 48_000, channels: Int = 1,
                   layoutTag: AudioChannelLayoutTag? = nil, channelLayout: AVAudioChannelLayout? = nil,
                   seconds: Double, frameRate: FrameRate = .rate30,
                   colorForFrame: @Sendable (Int) -> (UInt8, UInt8, UInt8) = { _ in (255, 255, 255) },
                   sample: (Int, Int) -> Float) async throws -> URL {
    let audioURL = directory.appending(path: "\(name).caf")
    let tagged = AVAudioChannelLayout(layoutTag: layoutTag ?? (channels == 1
        ? kAudioChannelLayoutTag_Mono : channels == 2 ? kAudioChannelLayoutTag_Stereo
        : kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)))
    let layout = try #require(channelLayout ?? tagged)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
    let frames = Int((seconds * rate).rounded())
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = buffer.frameCapacity
    let data = try #require(buffer.floatChannelData)
    for channel in 0..<channels {
        for frame in 0..<frames { data[channel][frame] = sample(frame, channel) }
    }
    do {
        let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
        try file.write(from: buffer)
    }
    let video = directory.appending(path: "\(name)-picture.mp4")
    try await writeTestVideo(to: video, frameRate: frameRate,
                             frameCount: max(2, Int((seconds * frameRate.value).rounded(.up))), colorForFrame: colorForFrame)
    let composition = AVMutableComposition()
    let duration = CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(rate))
    for (url, type): (URL, AVMediaType) in [(video, .video), (audioURL, .audio)] {
        let asset = AVURLAsset(url: url)
        let input = try #require(try await asset.loadTracks(withMediaType: type).first)
        let track = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        let available = try await asset.load(.duration)
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: min(duration, available)), of: input, at: .zero)
    }
    let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    let output = directory.appending(path: "\(name).mov")
    session.outputURL = output
    session.outputFileType = .mov
    await session.export()
    guard session.status == .completed else { throw session.error ?? LuttyError.message("Could not create \(name).") }
    return output
}

/// Uniform values in [−1, 1) from a 64-bit LCG, using the top 53 bits as an unsigned mantissa.
public struct TestNoise: Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(UInt64(1) << 53) * 2 - 1
    }
}

/// A serialized layout that carries only `tag`, as a source file's track does.
public func taggedLayoutData(_ tag: AudioChannelLayoutTag) -> Data {
    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag = tag
    return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
}

/// Renders interleaved source frames through `AudioExportRenderer`, the path every processed export
/// takes, and returns the delivered interleaved frames placed by their delivered frame index. The
/// chain's channel roles come from the source layout, as `AudioPipe` derives them.
package func renderDelivery(_ input: [Float], delivery: AudioDeliveryFormat, edits: AudioEdits = AudioEdits(),
                            gain: Double = 1) throws -> [Float] {
    let labels = AudioChannelLayoutLabels.labels(in: delivery.sourceLayout, channelCount: delivery.sourceChannels)
    let renderer = try AudioExportRenderer(edits: edits, gain: gain, delivery: delivery, channelLabels: labels)
    let outputs = delivery.outputChannels
    var result = [Float](repeating: 0, count: input.count / delivery.sourceChannels * outputs)
    let sink: AudioExportRenderer.Sink = { samples, start in
        for (offset, value) in samples.enumerated() {
            let index = Int(start) * outputs + offset
            if index < result.count { result[index] = value }
        }
    }
    try input.withUnsafeBufferPointer { try renderer.render($0, at: 0, into: sink) }
    try renderer.finish(into: sink)
    return result
}

/// The delivered gain of each source channel into each output, from one impulse per channel in its
/// own 512-frame slot, rendered through the export renderer. Rows are source channels.
public func deliveredGains(sourceChannels: Int, outputChannels: Int, layout: Data?) throws -> [[Float]] {
    let slot = 512
    let amplitude: Float = 0.5
    var input = [Float](repeating: 0, count: sourceChannels * slot * sourceChannels)
    for channel in 0..<sourceChannels {
        input[(channel * slot + 128) * sourceChannels + channel] = amplitude
    }
    let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: sourceChannels,
                                       outputChannels: outputChannels, ceilingDB: AudioTruePeak.defaultCeilingDB,
                                       sourceLayout: layout, aac: nil)
    let output = try renderDelivery(input, delivery: delivery)
    return (0..<sourceChannels).map { channel in
        (0..<outputChannels).map { target in
            let values = (channel * slot..<(channel + 1) * slot).map { output[$0 * outputChannels + target] }
            return (values.max { abs($0) < abs($1) } ?? 0) / amplitude
        }
    }
}
