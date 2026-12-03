import Accelerate
@preconcurrency import AVFoundation
import Foundation
import MediaToolbox

public struct StereoWaveform: Sendable {
    public let left: [Float]
    public let right: [Float]
    public let channelCount: Int
}

public enum AudioEditing {
    /// Reuse this result when only gain or EQ changes on the same player asset.
    public struct LoudnessAnalysis: Sendable {
        fileprivate let asset: AnalyzedAsset
        fileprivate let source: AudioEdits
        fileprivate let gains: [CMPersistentTrackID: Double]

        public func matches(_ asset: AVAsset, edits: AudioEdits) -> Bool {
            self.asset.reference === asset && source == edits.loudnessSource
        }
    }

    // The weak asset is assigned at initialization and is only read for identity comparisons.
    fileprivate final class AnalyzedAsset: @unchecked Sendable {
        private(set) weak var reference: AVAsset?

        init(_ asset: AVAsset) { reference = asset }
    }

    /// Prepare an updated mix without replacing the player item or changing its playhead.
    public static func playbackMix(for asset: AVAsset, edits: AudioEdits,
                                   analysis: LoudnessAnalysis? = nil) async throws -> AVAudioMix? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard !edits.isNeutral else { return nil }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        var parameters: [AVAudioMixInputParameters] = []
        let matching = analysis.flatMap { $0.matches(asset, edits: edits) ? $0 : nil }
        for track in tracks {
            let gain = try await gain(for: track, asset: asset, edits: edits, analysis: matching)
            parameters.append(try inputParameters(for: track, edits: edits, gain: gain))
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        return mix
    }

    /// Stream the edited audio on a non-main executor, with cancellation checked between decoder buffers.
    public static func measureLoudness(for asset: AVAsset, edits: AudioEdits) async throws -> LoudnessAnalysis? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var gains: [CMPersistentTrackID: Double] = [:]
        for track in tracks {
            gains[track.trackID] = try await gain(for: track, asset: asset, edits: edits, analysis: nil)
        }
        return LoudnessAnalysis(asset: AnalyzedAsset(asset), source: edits.loudnessSource, gains: gains)
    }

    public static func waveform(from sourceURL: URL, timeline: TimelineEdits = .init(),
                                bins: Int = 256) async throws -> StereoWaveform? {
        try await waveform(for: timeline.asset(from: sourceURL), bins: bins)
    }

    /// Read the primary audio track and retain its peaks in edited timeline coordinates.
    public static func waveform(for asset: AVAsset, bins: Int = 256) async throws -> StereoWaveform? {
        let count = max(1, min(4_096, bins))
        guard let track = try await primaryTrack(in: asset) else { return nil }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, let stream = try await format(of: track) else { return nil }
        let channelCount = Int(stream.mChannelsPerFrame)
        var left = [Float](repeating: 0, count: count)
        var right = left
        try read(asset: asset, track: track, copySamples: false) { sample, buffers, format in
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let stride = Int(first.mNumberChannels)
            let start = sample.presentationTimeStamp.seconds
            guard stride > 0, format.mSampleRate > 0, start.isFinite else { return }
            let length = min(sample.numSamples, Int(first.mDataByteSize) / (stride * MemoryLayout<Float>.size))
            let binSeconds = duration / Double(count)
            var offset = start < 0 ? Int(min(Double(length), ceil(-start * format.mSampleRate))) : 0
            while offset < length {
                let time = start + Double(offset) / format.mSampleRate
                guard time < duration else { break }
                let bin = min(count - 1, max(0, Int(floor(time / binSeconds))))
                let nextTime = min(duration, Double(bin + 1) * binSeconds)
                let binEnd = Int(min(Double(length), ceil((nextTime - start) * format.mSampleRate)))
                let next = max(offset + 1, binEnd)
                var peak: Float = 0
                vDSP_maxmgv(data + offset * stride, stride, &peak, vDSP_Length(next - offset))
                if peak.isFinite { left[bin] = max(left[bin], peak) }
                if stride > 1 {
                    vDSP_maxmgv(data + offset * stride + 1, stride, &peak, vDSP_Length(next - offset))
                    if peak.isFinite { right[bin] = max(right[bin], peak) }
                }
                offset = next
            }
        }
        return StereoWaveform(left: left, right: right, channelCount: channelCount)
    }

    /// Track metadata is available before the full waveform has been decoded.
    public static func channelCount(for asset: AVAsset) async throws -> Int {
        guard let track = try await primaryTrack(in: asset), let stream = try await format(of: track) else { return 0 }
        return Int(stream.mChannelsPerFrame)
    }

    private static func primaryTrack(in asset: AVAsset) async throws -> AVAssetTrack? {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        for track in tracks where try await track.load(.isEnabled) { return track }
        return tracks.first
    }

    static func format(of track: AVAssetTrack) async throws -> AudioStreamBasicDescription? {
        let formats = try await track.load(.formatDescriptions)
        return formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
    }

    static let floatPCM: [String: Int] = [
        AVFormatIDKey: Int(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: 1, AVLinearPCMIsBigEndianKey: 0, AVLinearPCMIsNonInterleaved: 0,
    ]

    static func gain(for track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                     analysis: LoudnessAnalysis?) async throws -> Double {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return 1 }
        if let measured = analysis?.gains[track.trackID] { return measured }
        let source = edits.loudnessSource
        var processor: AudioProcessor?
        var meter: AudioLoudnessMeter?
        var previousEnd: Double?
        try read(asset: asset, track: track, copySamples: !source.isNeutral) { sample, buffers, format in
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let channels = Int(first.mNumberChannels)
            guard channels > 0, format.mSampleRate > 0 else { return }
            if meter == nil {
                meter = AudioLoudnessMeter(rate: format.mSampleRate, channels: channels)
                if !source.isNeutral { processor = AudioProcessor(edits: source, rate: format.mSampleRate, channels: channels) }
            }
            let frames = min(sample.numSamples, Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            let start = sample.presentationTimeStamp.seconds
            if let previousEnd, abs(start - previousEnd) > 2 / format.mSampleRate { processor?.reset() }
            previousEnd = start + Double(frames) / format.mSampleRate
            processor?.process(buffers, frames: frames)
            meter?.append(data, frames: frames, channels: channels)
        }
        return meter?.gain ?? 1
    }

    private static func read(asset: AVAsset, track: AVAssetTrack, copySamples: Bool, body: (
        CMSampleBuffer, UnsafeMutableAudioBufferListPointer, AudioStreamBasicDescription
    ) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: floatPCM)
        output.alwaysCopiesSampleData = copySamples
        guard reader.canAdd(output) else { throw LuttyError.message("Could not decode this audio track.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start audio decoding.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = output.copyNextSampleBuffer() else { return false }
            if let description = sample.formatDescription,
               let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                try sample.withAudioBufferList { buffers, _ in try body(sample, buffers, format) }
            }
            return true
        }) {}
        if let error = reader.error { throw error }
    }

    static func inputParameters(for track: AVAssetTrack, edits: AudioEdits, gain: Double) throws -> AVAudioMixInputParameters {
        let parameters = AVMutableAudioMixInputParameters(track: track)
        if edits.silencesTrack {
            parameters.setVolume(0, at: .zero)
        } else {
            parameters.audioTapProcessor = try AudioPlayerTap.make(edits: edits, gain: gain)
        }
        return parameters
    }
}

private final class AudioPlayerTap {
    private let edits: AudioEdits
    private let gain: Double
    private var processor: AudioProcessor?

    private init(edits: AudioEdits, gain: Double) {
        self.edits = edits
        self.gain = gain
    }

    static func make(edits: AudioEdits, gain: Double) throws -> MTAudioProcessingTap {
        let client = AudioPlayerTap(edits: edits, gain: gain)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(client).toOpaque(),
            init: { _, clientInfo, storage in
                guard let clientInfo else { return }
                storage.pointee = Unmanaged<AudioPlayerTap>.fromOpaque(clientInfo).retain().toOpaque()
            },
            finalize: { tap in Unmanaged<AudioPlayerTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                let client = AudioPlayerTap.client(for: tap)
                let pcm = format.pointee
                guard pcm.mFormatID == kAudioFormatLinearPCM, pcm.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      pcm.mBitsPerChannel == 32, pcm.mSampleRate > 0, pcm.mChannelsPerFrame > 0 else {
                    client.processor = nil
                    return
                }
                client.processor = AudioProcessor(edits: client.edits, rate: pcm.mSampleRate,
                                                  channels: Int(pcm.mChannelsPerFrame), normalizedGain: client.gain)
            },
            unprepare: { tap in AudioPlayerTap.client(for: tap).processor = nil },
            process: { tap, frames, _, buffers, received, flags in
                let result = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flags, nil, received)
                guard result == noErr else { received.pointee = 0; return }
                let client = AudioPlayerTap.client(for: tap)
                if flags.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0 { client.processor?.reset() }
                client.processor?.process(UnsafeMutableAudioBufferListPointer(buffers), frames: received.pointee)
            }
        )
        var tap: MTAudioProcessingTap?
        let result = withExtendedLifetime(client) {
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        }
        guard result == noErr, let tap else { throw LuttyError.message("Could not set up audio effects.") }
        return tap
    }

    private static func client(for tap: MTAudioProcessingTap) -> AudioPlayerTap {
        Unmanaged<AudioPlayerTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }
}
