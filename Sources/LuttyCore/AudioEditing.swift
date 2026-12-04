import Accelerate
@preconcurrency import AVFoundation
import Foundation
import MediaToolbox
import os
import QuartzCore

public struct StereoWaveform: Sendable {
    public let left: [Float]
    public let right: [Float]
    public let channelCount: Int
}

public enum AudioEditing {
    /// The player owns this asset snapshot. Background mix setup and decoding only read it.
    package struct PlaybackSource: @unchecked Sendable {
        fileprivate let asset: AVAsset

        package init(_ asset: AVAsset) { self.asset = asset }
    }

    package static func playbackSession(for source: PlaybackSource, edits: AudioEdits,
                                        analysis: LoudnessAnalysis?) async throws -> (mix: AVAudioMix, session: PlaybackSession)? {
        try await playbackSession(for: source.asset, edits: edits, analysis: analysis)
    }

    package static func measureLoudness(for source: PlaybackSource, edits: AudioEdits) async throws -> LoudnessAnalysis? {
        try await measureLoudness(for: source.asset, edits: edits)
    }

    /// Manual gain is a trim on top of the normalization gain and can reuse this analysis.
    public struct LoudnessAnalysis: Sendable {
        fileprivate let asset: AnalyzedAsset
        fileprivate let source: AudioEdits
        fileprivate let gains: [CMPersistentTrackID: Double]
        fileprivate let loudnessLUFS: [CMPersistentTrackID: Double]

        public var integratedLUFS: Double? {
            loudnessLUFS.values.first
        }

        public func matches(_ asset: AVAsset, edits: AudioEdits) -> Bool {
            self.asset.reference === asset && source == edits.loudnessSource
        }
    }

    /// Persistent per-player-item tap handle that updates DSP parameters with smoothing
    /// and exposes live post-processing meter readings without rebuilding `AVAudioMix`.
    public final class PlaybackSession: @unchecked Sendable {
        private let asset: AnalyzedAsset
        private let taps: [CMPersistentTrackID: AudioPlayerTap]
        private let primaryTrackID: CMPersistentTrackID?

        fileprivate init(asset: AVAsset, taps: [CMPersistentTrackID: AudioPlayerTap],
                         primaryTrackID: CMPersistentTrackID?) {
            self.asset = AnalyzedAsset(asset)
            self.taps = taps
            self.primaryTrackID = primaryTrackID
        }

        public func matches(_ asset: AVAsset) -> Bool {
            self.asset.reference === asset
        }

        public func update(edits: AudioEdits, analysis: LoudnessAnalysis? = nil) {
            let matching = asset.reference.flatMap { reference in
                analysis.flatMap { $0.matches(reference, edits: edits) ? $0 : nil }
            }
            for (trackID, tap) in taps {
                let normalizedGain: Double? = (edits.normalizeLoudness && !edits.silencesTrack)
                    ? matching?.gains[trackID] : 1.0
                tap.update(edits: edits, gain: normalizedGain)
            }
        }

        /// Returns the peak/RMS/limiting snapshot accumulated since the previous poll.
        public func pollMeter() -> AudioMeterReading? {
            if let primaryTrackID, let tap = taps[primaryTrackID] {
                return tap.pollMeter()
            }
            return taps.values.first?.pollMeter()
        }
    }

    struct BoundaryFade: Equatable {
        let timeRange: CMTimeRange
        let isFadeIn: Bool
    }

    // The weak asset is assigned at initialization and is only read for identity comparisons.
    fileprivate final class AnalyzedAsset: @unchecked Sendable {
        private(set) weak var reference: AVAsset?

        init(_ asset: AVAsset) { reference = asset }
    }

    /// Build a persistent playback mix + live session once per `AVPlayerItem` so slider changes
    /// update parameters smoothly in-place and meters reflect the processed output.
    public static func playbackSession(for asset: AVAsset, edits: AudioEdits,
                                       analysis: LoudnessAnalysis? = nil) async throws -> (mix: AVAudioMix, session: PlaybackSession)? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let primary = try await primaryTrack(in: asset)
        let matching = analysis.flatMap { $0.matches(asset, edits: edits) ? $0 : nil }
        var parameters: [AVAudioMixInputParameters] = []
        var taps: [CMPersistentTrackID: AudioPlayerTap] = [:]
        for track in tracks {
            let normalizedGain = try await gain(for: track, asset: asset, edits: edits, analysis: matching)
            let params = AVMutableAudioMixInputParameters(track: track)
            let (tap, client) = try AudioPlayerTap.makeWithClient(
                edits: edits, gain: normalizedGain, fades: boundaryFades(for: track),
                channelLabels: channelLabels(for: try await track.load(.formatDescriptions).first), meterOutput: true
            )
            params.audioTapProcessor = tap
            parameters.append(params)
            taps[track.trackID] = client
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        let session = PlaybackSession(asset: asset, taps: taps, primaryTrackID: primary?.trackID)
        return (mix, session)
    }

    /// Prepare an updated mix without replacing the player item or changing its playhead.
    public static func playbackMix(for asset: AVAsset, edits: AudioEdits,
                                   analysis: LoudnessAnalysis? = nil) async throws -> AVAudioMix? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let needsFades = tracks.contains { hasBoundaryFades(for: $0) }
        guard !edits.isNeutral || needsFades else { return nil }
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

    /// Stream the edited audio on a reader queue, with cancellation checked between decoder buffers.
    public static func measureLoudness(for asset: AVAsset, edits: AudioEdits) async throws -> LoudnessAnalysis? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var gains: [CMPersistentTrackID: Double] = [:]
        var lufs: [CMPersistentTrackID: Double] = [:]
        for track in tracks {
            let measured = try await measureTrack(track, asset: asset, edits: edits)
            gains[track.trackID] = measured.gain
            if let integrated = measured.integratedLUFS { lufs[track.trackID] = integrated }
        }
        return LoudnessAnalysis(asset: AnalyzedAsset(asset), source: edits.loudnessSource,
                                gains: gains, loudnessLUFS: lufs)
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
        return try await waveform(for: asset, track: track, duration: duration, count: count,
                                  channelCount: Int(stream.mChannelsPerFrame), on: MediaReaderQueue("audio.waveform"))
    }

    private static func waveform(for asset: AVAsset, track: AVAssetTrack, duration: Double, count: Int,
                                 channelCount: Int, on queue: isolated MediaReaderQueue) throws -> StereoWaveform {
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

    // MARK: Boundary fades at timeline cuts and gap edges

    static let boundaryFadeSeconds = 0.008
    private static let fadeTimeScale: CMTimeScale = 60_000

    static func hasBoundaryFades(for track: AVAssetTrack) -> Bool {
        !boundaryFades(for: track).isEmpty
    }

    /// Fade around composition segment joins and gaps using the timeline's actual audio times.
    static func boundaryFades(for track: AVAssetTrack) -> [BoundaryFade] {
        guard let track = track as? AVCompositionTrack else { return [] }
        let segments = track.segments.filter { !$0.isEmpty && $0.timeMapping.target.duration > .zero }
        return segments.enumerated().flatMap { index, segment -> [BoundaryFade] in
            let target = segment.timeMapping.target
            let fadeSeconds = min(boundaryFadeSeconds, target.duration.seconds * 0.45)
            let length = CMTime(seconds: fadeSeconds, preferredTimescale: fadeTimeScale)
            guard length > .zero else { return [] }
            let fadeOut = BoundaryFade(timeRange: CMTimeRange(start: target.end - length, end: target.end),
                                       isFadeIn: false)
            guard index > 0 || target.start > .zero || segment.timeMapping.source.start > .zero else {
                return [fadeOut]
            }
            let fadeIn = BoundaryFade(timeRange: CMTimeRange(start: target.start, duration: length),
                                      isFadeIn: true)
            return [fadeIn, fadeOut]
        }
    }

    /// Render the ramps at sample resolution. AVAudioMix ramps can interpolate across a
    /// butt join in one render slice and miss the zero-volume point between adjacent ramps.
    static func applyBoundaryFades(_ fades: [BoundaryFade], to buffers: UnsafeMutableAudioBufferListPointer,
                                               frames: Int, start: CMTime, rate: Double) {
        guard !fades.isEmpty, frames > 0, start.isNumeric, rate > 0 else { return }
        let end = start.seconds + Double(frames) / rate
        // The ranges are time-ordered and non-overlapping. Skip everything that ended before this slice.
        var lower = 0
        var upper = fades.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if fades[mid].timeRange.end <= start { lower = mid + 1 } else { upper = mid }
        }
        for index in lower..<fades.count {
            let fade = fades[index]
            let fadeStart = fade.timeRange.start.seconds
            guard fadeStart < end else { break }
            let fadeFrames = fade.timeRange.duration.seconds * rate
            let startFrame = (fade.timeRange.start - start).seconds * rate
            let endFrame = (fade.timeRange.end - start).seconds * rate
            // Keep an edge on its exact sample when the seconds conversion rounds just above it.
            let first = Int(max(0, ceil(startFrame - 1e-7)))
            let last = Int(min(Double(frames), ceil(endFrame - 1e-7)))
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels)
                guard channels > 0 else { continue }
                let count = min(last, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size))
                guard first < count else { continue }
                for frame in first..<count {
                    let progress = min(1, max(0, (Double(frame) - startFrame) / fadeFrames))
                    let gain = Float(fade.isFadeIn ? sin(progress * .pi / 2) : cos(progress * .pi / 2))
                    let sample = frame * channels
                    for channel in 0..<channels { data[sample + channel] *= gain }
                }
            }
        }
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

    private static func channelLabels(for description: CMAudioFormatDescription?) -> [AudioChannelLabel]? {
        guard let description, let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description) else {
            return nil
        }
        var layoutSize = 0
        let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize)
        return AudioLoudnessMeter.labels(for: layoutSize > 0 ? layout : nil,
                                         channelCount: Int(stream.pointee.mChannelsPerFrame))
    }

    static let floatPCM: [String: Int] = [
        AVFormatIDKey: Int(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: 1, AVLinearPCMIsBigEndianKey: 0, AVLinearPCMIsNonInterleaved: 0,
    ]

    static func gain(for track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                     analysis: LoudnessAnalysis?) async throws -> Double {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return 1 }
        if let measured = analysis?.gains[track.trackID] { return measured }
        return try await measureTrack(track, asset: asset, edits: edits).gain
    }

    private static func measureTrack(_ track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                                     on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.loudness"))
        throws -> (gain: Double, integratedLUFS: Double?) {
        let source = edits.loudnessSource
        let measured = try measurePass(track, asset: asset, edits: source)
        var reference = measured
        // A very quiet signal can fall below the absolute gate with the expander enabled.
        // Estimate an initial boost before expansion in that case, then measure again at output level.
        if measured?.integratedLUFS == nil, source.noiseReduction > 0 {
            var unexpanded = source
            unexpanded.noiseReduction = 0
            reference = try measurePass(track, asset: asset, edits: unexpanded)
        }
        guard let initial = reference, initial.integratedLUFS != nil else { return (1, nil) }
        var gain = initial.gain
        let ceiling = AudioLoudnessMeter.limiterCeilingLinear
        // Leave headroom in the fast-path check for the limiter's intersample detector.
        if source.noiseReduction > 0 || initial.peak * gain > ceiling * 0.8 {
            let target = AudioLoudnessMeter.defaultTargetLUFS
            var bestGain = gain
            var bestError = Double.infinity
            for _ in 0..<4 {
                guard let rendered = try measurePass(track, asset: asset, edits: source, normalizedGain: gain),
                      let result = rendered.integratedLUFS else { break }
                let error = target - result
                if abs(error) < bestError {
                    bestError = abs(error)
                    bestGain = gain
                }
                if abs(error) < 0.05 { break }
                gain *= pow(10.0, min(12, max(-12, error)) / 20.0)
            }
            gain = bestGain
        }
        return (gain, measured?.integratedLUFS)
    }

    private static func measurePass(_ track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                                    normalizedGain: Double? = nil) throws -> AudioLoudnessMeter? {
        var processor: AudioProcessor?
        var meter: AudioLoudnessMeter?
        var previousEnd: Double?
        let process = !edits.isNeutral || normalizedGain != nil
        let fades = boundaryFades(for: track)
        try read(asset: asset, track: track, copySamples: process || !fades.isEmpty) { sample, buffers, format in
            guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let channels = Int(first.mNumberChannels)
            guard channels > 0, format.mSampleRate > 0 else { return }
            if meter == nil {
                var layoutSize = 0
                let layout = sample.formatDescription.flatMap {
                    CMAudioFormatDescriptionGetChannelLayout($0, sizeOut: &layoutSize)
                }
                let weights = AudioLoudnessMeter.weights(for: layoutSize > 0 ? layout : nil, channelCount: channels)
                meter = AudioLoudnessMeter(rate: format.mSampleRate, channels: channels, channelWeights: weights)
                if process {
                    processor = AudioProcessor(edits: edits, rate: format.mSampleRate, channels: channels,
                                               normalizedGain: normalizedGain ?? 1, applyLimiter: normalizedGain != nil,
                                               channelLabels: channelLabels(for: sample.formatDescription))
                }
            }
            let frames = min(sample.numSamples, Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            let start = sample.presentationTimeStamp.seconds
            if let previousEnd, start.isFinite, abs(start - previousEnd) > 2 / format.mSampleRate {
                processor?.reset()
                let missingFrames = (start - previousEnd) * format.mSampleRate
                if missingFrames > 0 {
                    meter?.append(nil, frames: Int(missingFrames.rounded()), channels: channels)
                }
            }
            previousEnd = start.isFinite ? start + Double(frames) / format.mSampleRate : nil
            applyBoundaryFades(fades, to: buffers, frames: frames,
                               start: sample.presentationTimeStamp, rate: format.mSampleRate)
            processor?.process(buffers, frames: frames)
            meter?.append(data, frames: frames, channels: channels)
        }
        return meter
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
            let fades = boundaryFades(for: track)
            if !edits.isNeutral || !fades.isEmpty {
                parameters.audioTapProcessor = try AudioPlayerTap.makeWithClient(
                    edits: edits, gain: gain, fades: fades,
                    channelLabels: channelLabels(for: (track.formatDescriptions as? [CMAudioFormatDescription])?.first),
                    meterOutput: false
                ).tap
            }
        }
        return parameters
    }
}

private final class AudioPlayerTap: @unchecked Sendable {
    private struct ParameterState: Sendable {
        var edits: AudioEdits
        var gain: Double
        var version: UInt64
    }

    private struct MeterState: Sendable {
        var leftPeak: Float = 0
        var rightPeak: Float = 0
        var leftRMS: Float = 0
        var rightRMS: Float = 0
        var clipped: Bool = false
        var limiting: Bool = false
        var channelCount: Int = 0
        var timestamp: Double = 0
        var hasData: Bool = false
    }

    private let parameterLock: OSAllocatedUnfairLock<ParameterState>
    private let meterLock = OSAllocatedUnfairLock(initialState: MeterState())
    private let meterOutput: Bool
    private let fades: [AudioEditing.BoundaryFade]
    private let channelLabels: [AudioChannelLabel]?
    private var rate = 0.0
    private var appliedVersion: UInt64 = 0
    private var processor: AudioProcessor?

    private init(edits: AudioEdits, gain: Double, fades: [AudioEditing.BoundaryFade],
                 channelLabels: [AudioChannelLabel]?, meterOutput: Bool) {
        self.parameterLock = OSAllocatedUnfairLock(initialState: ParameterState(edits: edits, gain: gain, version: 1))
        self.meterOutput = meterOutput
        self.fades = fades
        self.channelLabels = channelLabels
    }

    func update(edits: AudioEdits, gain: Double?) {
        parameterLock.withLock { state in
            state.edits = edits
            if let gain { state.gain = gain }
            state.version &+= 1
        }
    }

    func pollMeter() -> AudioMeterReading? {
        meterLock.withLock { state in
            guard state.hasData else { return nil }
            let reading = AudioMeterReading(
                leftPeak: state.leftPeak,
                rightPeak: state.rightPeak,
                leftRMS: state.leftRMS,
                rightRMS: state.rightRMS,
                clipped: state.clipped,
                limiting: state.limiting,
                channelCount: state.channelCount,
                timestamp: state.timestamp
            )
            // A poll consumes the collected reading.
            state.leftPeak = 0
            state.rightPeak = 0
            state.clipped = false
            state.limiting = false
            state.hasData = false
            return reading
        }
    }

    static func makeWithClient(edits: AudioEdits, gain: Double, fades: [AudioEditing.BoundaryFade],
                               channelLabels: [AudioChannelLabel]?, meterOutput: Bool)
        throws -> (tap: MTAudioProcessingTap, client: AudioPlayerTap) {
        let client = AudioPlayerTap(
            edits: edits, gain: gain, fades: fades, channelLabels: channelLabels, meterOutput: meterOutput
        )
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
                let snapshot = client.parameterLock.withLock { $0 }
                client.appliedVersion = snapshot.version
                client.rate = pcm.mSampleRate
                client.processor = AudioProcessor(edits: snapshot.edits, rate: pcm.mSampleRate,
                                                  channels: Int(pcm.mChannelsPerFrame), normalizedGain: snapshot.gain,
                                                  applyLimiter: client.meterOutput || !snapshot.edits.isNeutral,
                                                  channelLabels: client.channelLabels)
            },
            unprepare: { tap in AudioPlayerTap.client(for: tap).processor = nil },
            process: { tap, frames, _, buffers, received, flags in
                var range = CMTimeRange.invalid
                let result = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flags, &range, received)
                guard result == noErr else { received.pointee = 0; return }
                let client = AudioPlayerTap.client(for: tap)
                guard client.processor != nil else { return }
                if flags.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0 {
                    client.processor?.reset()
                }
                // Non-blocking parameter poll on the real-time audio thread.
                let latest = client.parameterLock.withLockIfAvailable { state -> ParameterState? in
                    guard state.version != client.appliedVersion else { return nil }
                    return state
                }
                if let latest = latest ?? nil {
                    client.appliedVersion = latest.version
                    client.processor?.update(edits: latest.edits, normalizedGain: latest.gain)
                }
                let bufferList = UnsafeMutableAudioBufferListPointer(buffers)
                AudioEditing.applyBoundaryFades(client.fades, to: bufferList, frames: received.pointee,
                                                start: range.start, rate: client.rate)
                if client.meterOutput {
                    let now = CACurrentMediaTime()
                    if let reading = client.processor?.processWithMeter(bufferList, frames: received.pointee, timestamp: now) {
                        client.meterLock.withLockIfAvailable { state in
                            if now - state.timestamp >= 0.25 {
                                state = MeterState()
                            }
                            state.leftPeak = max(state.leftPeak, reading.leftPeak)
                            state.rightPeak = max(state.rightPeak, reading.rightPeak)
                            state.leftRMS = reading.leftRMS
                            state.rightRMS = reading.rightRMS
                            state.clipped = state.clipped || reading.clipped
                            state.limiting = state.limiting || reading.limiting
                            state.channelCount = reading.channelCount
                            state.timestamp = reading.timestamp
                            state.hasData = true
                        }
                    }
                } else {
                    client.processor?.process(bufferList, frames: received.pointee)
                }
            }
        )
        var tap: MTAudioProcessingTap?
        let result = withExtendedLifetime(client) {
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        }
        guard result == noErr, let tap else { throw LuttyError.message("Could not set up audio effects.") }
        return (tap, client)
    }

    private static func client(for tap: MTAudioProcessingTap) -> AudioPlayerTap {
        Unmanaged<AudioPlayerTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }
}
