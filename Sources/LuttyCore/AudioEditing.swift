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
    /// An analysis is keyed by the asset, the edits that shape loudness, and for each track the
    /// delivered rate, channel count and true-peak ceiling it was measured in.
    public struct LoudnessAnalysis: Sendable {
        fileprivate let asset: AnalyzedAsset
        fileprivate let source: AudioEdits
        fileprivate let gains: [CMPersistentTrackID: Double]
        fileprivate let loudnessLUFS: [CMPersistentTrackID: Double]
        fileprivate let formats: [CMPersistentTrackID: AudioDeliveryFormat.Key]
        /// Whether every track was measured in its preview format.
        fileprivate let isPreview: Bool
        fileprivate let primaryTrackID: CMPersistentTrackID?
        /// The true-peak ceiling the primary track's gain was computed with.
        public let ceilingDB: Double

        /// Integrated loudness of the primary track before normalisation, after the rest of the chain.
        public var integratedLUFS: Double? {
            if let primaryTrackID, let value = loudnessLUFS[primaryTrackID] { return value }
            return loudnessLUFS.values.first
        }

        /// The normalization gain of the primary track, in decibels.
        public var gainDB: Double? {
            let gain = primaryTrackID.flatMap { gains[$0] } ?? gains.values.first
            return gain.map { 20 * log10($0) }
        }

        /// The target the gains aim for.
        public var target: AudioEdits.LoudnessTarget { source.resolvedLoudnessTarget }

        /// Whether this preview analysis applies to `edits` on `asset`.
        public func matches(_ asset: AVAsset, edits: AudioEdits) -> Bool {
            isPreview && self.asset.reference === asset && source == edits.loudnessSource
        }

        /// Whether this analysis was measured for these deliveries.
        func matches(_ asset: AVAsset, edits: AudioEdits, deliveries: [CMPersistentTrackID: AudioDeliveryFormat]) -> Bool {
            self.asset.reference === asset && source == edits.loudnessSource
                && deliveries.allSatisfy { formats[$0.key] == $0.value.key }
        }

        fileprivate func gain(for trackID: CMPersistentTrackID, edits: AudioEdits,
                              delivery: AudioDeliveryFormat) -> Double? {
            guard source == edits.loudnessSource, formats[trackID] == delivery.key else { return nil }
            return gains[trackID]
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

        /// Whether every tap already has the Denoise and Voice stages `edits` use. When false,
        /// build a new session: the stages set the chain's latency, which cannot change in place.
        public func accommodates(_ edits: AudioEdits) -> Bool {
            taps.values.allSatisfy { $0.accommodates(edits) }
        }

        /// Delay of the primary track's chain. Each tap reads this much audio ahead after every
        /// start or seek, so preview plays in sync with the picture, as export does.
        public var latencySeconds: Double {
            primaryTap?.latencySeconds ?? 0
        }

        /// The engines the primary track's prepared chain runs, or nil before playback prepares it.
        public var engines: AudioCleanupEngines? {
            primaryTap?.preparedEngines
        }

        /// A problem that stops the preview applying the audio adjustments, such as an unsupported format.
        public var issue: String? {
            taps.values.lazy.compactMap(\.issue).first
        }

        /// Applies `edits` in place. Returns false, leaving the session unchanged, when the edits
        /// need a stage this session lacks.
        @discardableResult
        public func update(edits: AudioEdits, analysis: LoudnessAnalysis? = nil) -> Bool {
            guard accommodates(edits) else { return false }
            let matching = asset.reference.flatMap { reference in
                analysis.flatMap { $0.matches(reference, edits: edits) ? $0 : nil }
            }
            for (trackID, tap) in taps {
                let normalizedGain: Double? = (edits.normalizeLoudness && !edits.silencesTrack)
                    ? matching?.gains[trackID] : 1.0
                tap.update(edits: edits, gain: normalizedGain)
            }
            return true
        }

        /// Returns the peak/RMS/limiting snapshot accumulated since the previous poll.
        public func pollMeter() -> AudioMeterReading? {
            primaryTap?.pollMeter()
        }

        private var primaryTap: AudioPlayerTap? {
            if let primaryTrackID, let tap = taps[primaryTrackID] { return tap }
            return taps.values.first
        }
    }

    struct BoundaryFade: Equatable, @unchecked Sendable {
        let timeRange: CMTimeRange
        let isFadeIn: Bool
    }

    /// An overlapping equal-power crossfade centred on a join between two non-contiguous source ranges.
    /// The composition track carries the outgoing audio before the join and the incoming audio after
    /// it; the handles supply the other side of the overlap.
    struct BoundaryCrossfade: Equatable, @unchecked Sendable {
        let join: CMTime
        /// Frames on each side of the join at the plan's sample rate.
        let halfFrames: Int
        /// Interleaved incoming source audio for the `halfFrames` before the join.
        let incoming: [Float]
        /// Interleaved outgoing source audio for the `halfFrames` after the join.
        let outgoing: [Float]
    }

    /// Fades and crossfades for one composition track. Crossfades apply only when the rendered
    /// format matches the handles; otherwise `fallbackFades` dips every boundary instead.
    struct BoundaryPlan: Equatable, @unchecked Sendable {
        var fades: [BoundaryFade] = []
        /// Ordered by join time.
        var crossfades: [BoundaryCrossfade] = []
        var fallbackFades: [BoundaryFade] = []
        var sampleRate = 0.0
        var channels = 0

        static let empty = BoundaryPlan()

        var isEmpty: Bool { fades.isEmpty && crossfades.isEmpty && fallbackFades.isEmpty }
    }

    // The weak asset is assigned at initialization and is only read for identity comparisons.
    fileprivate final class AnalyzedAsset: @unchecked Sendable {
        private(set) weak var reference: AVAsset?

        init(_ asset: AVAsset) { reference = asset }
    }

    /// Build a persistent playback mix + live session once per `AVPlayerItem` so slider changes
    /// update parameters smoothly in-place and meters reflect the processed output.
    /// Each tap renders its track ahead of the player on its own reader. `waitsForRenderer` is for
    /// readers that drive the mix faster than real time; a player never waits.
    public static func playbackSession(for asset: AVAsset, edits: AudioEdits, analysis: LoudnessAnalysis? = nil,
                                       waitsForRenderer: Bool = false) async throws -> (mix: AVAudioMix, session: PlaybackSession)? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let primary = try await primaryTrack(in: asset)
        let duration = try await asset.load(.duration)
        let matching = analysis.flatMap { $0.matches(asset, edits: edits) ? $0 : nil }
        var parameters: [AVAudioMixInputParameters] = []
        var taps: [CMPersistentTrackID: AudioPlayerTap] = [:]
        for track in tracks {
            let normalizedGain = try await gain(for: track, asset: asset, edits: edits, analysis: matching)
            let params = AVMutableAudioMixInputParameters(track: track)
            let description = try await track.load(.formatDescriptions).first
            let boundaries = try await boundaryPlan(for: track)
            let (tap, client) = try AudioPlayerTap.makeWithClient(
                edits: edits, gain: normalizedGain, boundaries: boundaries,
                channelLabels: channelLabels(for: description), channels: channelCount(of: description),
                meterOutput: true, stages: stages(for: edits, description: description, engines: .automatic),
                previewSource: .track(track, of: asset, duration: duration, description: description,
                                      boundaries: boundaries),
                waitsForRenderer: waitsForRenderer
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
        try await playbackMix(for: asset, edits: edits, analysis: analysis, engines: .automatic)
    }

    static func playbackMix(for asset: AVAsset, edits: AudioEdits, analysis: LoudnessAnalysis?,
                            engines: AudioProcessor.Engines) async throws -> AVAudioMix? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let needsFades = tracks.contains { hasBoundaryFades(for: $0) }
        guard !edits.isNeutral || needsFades else { return nil }
        var parameters: [AVAudioMixInputParameters] = []
        let matching = analysis.flatMap { $0.matches(asset, edits: edits) ? $0 : nil }
        let duration = try await asset.load(.duration)
        for track in tracks {
            let gain = try await gain(for: track, asset: asset, edits: edits, analysis: matching, engines: engines)
            let input = AVMutableAudioMixInputParameters(track: track)
            if edits.silencesTrack {
                input.setVolume(0, at: .zero)
            } else {
                let description = try await track.load(.formatDescriptions).first
                let boundaries = try await boundaryPlan(for: track)
                // This mix is read by asset readers, which run faster than real time.
                input.audioTapProcessor = try AudioPlayerTap.makeWithClient(
                    edits: edits, gain: gain, boundaries: boundaries,
                    channelLabels: channelLabels(for: description), channels: channelCount(of: description),
                    meterOutput: false, stages: stages(for: edits, description: description, engines: engines),
                    previewSource: .track(track, of: asset, duration: duration, description: description,
                                          boundaries: boundaries),
                    waitsForRenderer: true
                ).tap
            }
            parameters.append(input)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        return mix
    }

    /// A tap that applies only the timeline's fades and crossfades, for export and analysis readers
    /// that run the rest of the chain after sample-rate conversion. Nil when the track has no
    /// boundaries. Check the returned monitor after reading: a format the tap cannot process is an error.
    static func boundaryMix(for track: AVAssetTrack, plan: BoundaryPlan) throws -> (mix: AVAudioMix, monitor: BoundaryTapMonitor)? {
        guard !plan.isEmpty else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        let (tap, client) = try AudioPlayerTap.makeWithClient(
            edits: AudioEdits(), gain: 1, boundaries: plan, channelLabels: nil, channels: nil,
            meterOutput: false, stages: nil, processes: false
        )
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return (mix, BoundaryTapMonitor(client: client))
    }

    /// Reports whether a boundary tap skipped audio it could not process.
    final class BoundaryTapMonitor: @unchecked Sendable {
        private let client: AudioPlayerTap

        fileprivate init(client: AudioPlayerTap) { self.client = client }

        func check() throws {
            if let issue = client.issue { throw LuttyError.message("Could not apply cut fades: \(issue)") }
        }
    }

    /// Stream the edited audio on a reader queue, with cancellation checked between decoder buffers.
    /// The analysis is for preview: each track at its own rate and layout, limited to −1 dBTP.
    public static func measureLoudness(for asset: AVAsset, edits: AudioEdits) async throws -> LoudnessAnalysis? {
        try await measureLoudness(for: asset, edits: edits, ceilingDB: AudioTruePeak.defaultCeilingDB, engines: .automatic)
    }

    /// Preview analysis with another ceiling.
    static func measureLoudness(for asset: AVAsset, edits: AudioEdits, ceilingDB: Double,
                                engines: AudioProcessor.Engines) async throws -> LoudnessAnalysis? {
        try await measureLoudness(for: asset, edits: edits, deliveries: nil, ceilingDB: ceilingDB, engines: engines)
    }

    /// Measures each track in the format its export delivers. Tracks missing from `deliveries`
    /// use their preview format.
    static func measureLoudness(for asset: AVAsset, edits: AudioEdits,
                                deliveries: [CMPersistentTrackID: AudioDeliveryFormat]?,
                                ceilingDB: Double = AudioTruePeak.defaultCeilingDB,
                                engines: AudioProcessor.Engines = .automatic,
                                boundaryPlans: [CMPersistentTrackID: BoundaryPlan] = [:],
                                tracks: [AVAssetTrack]? = nil) async throws -> LoudnessAnalysis? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let tracks = if let tracks { tracks } else { try await asset.loadTracks(withMediaType: .audio) }
        let primary = try await primaryTrack(in: asset)
        var gains: [CMPersistentTrackID: Double] = [:]
        var lufs: [CMPersistentTrackID: Double] = [:]
        var formats: [CMPersistentTrackID: AudioDeliveryFormat.Key] = [:]
        var primaryCeiling = ceilingDB
        for track in tracks {
            guard let delivery = try await delivery(for: track, in: deliveries, ceilingDB: ceilingDB) else { continue }
            let plan = if let cached = boundaryPlans[track.trackID] { cached }
                else { try await boundaryPlan(for: track) }
            let labels = channelLabels(for: try await track.load(.formatDescriptions).first)
            let duration = try await asset.load(.duration)
            let measured = try await measureTrack(track, asset: asset, edits: edits, delivery: delivery,
                                                  channelLabels: labels, duration: duration, boundaries: plan,
                                                  engines: engines)
            gains[track.trackID] = measured.gain
            formats[track.trackID] = delivery.key
            if let integrated = measured.integratedLUFS { lufs[track.trackID] = integrated }
            if track.trackID == primary?.trackID { primaryCeiling = delivery.ceilingDB }
        }
        return LoudnessAnalysis(asset: AnalyzedAsset(asset), source: edits.loudnessSource, gains: gains,
                                loudnessLUFS: lufs, formats: formats, isPreview: deliveries == nil,
                                primaryTrackID: primary?.trackID, ceilingDB: primaryCeiling)
    }

    private static func delivery(for track: AVAssetTrack, in deliveries: [CMPersistentTrackID: AudioDeliveryFormat]?,
                                 ceilingDB: Double) async throws -> AudioDeliveryFormat? {
        if let delivery = deliveries?[track.trackID] { return delivery }
        guard let description = try await track.load(.formatDescriptions).first else { return nil }
        return AudioDeliveryFormat.preview(of: description, ceilingDB: ceilingDB)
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


    // MARK: Boundary fades and crossfades at timeline cuts and gap edges

    static let boundaryFadeSeconds = 0.008
    /// Overlap on each side of a ripple join, so a crossfade lasts twice this.
    static let crossfadeHalfSeconds = 0.010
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

    /// A join between adjacent composition segments that can take an overlapping crossfade.
    struct BoundaryJoin: Equatable, @unchecked Sendable {
        let join: CMTime
        let halfSeconds: Double
        let outgoingURL: URL
        let outgoingTrackID: CMPersistentTrackID
        /// Source time just after the outgoing segment ends.
        let outgoingSourceEnd: CMTime
        let incomingURL: URL
        let incomingTrackID: CMPersistentTrackID
        /// Source time where the incoming segment starts.
        let incomingSourceStart: CMTime
    }

    /// Joins where two non-empty segments meet with a source discontinuity. Contiguous splits are
    /// left out: they play straight through, with no fade or crossfade.
    static func boundaryJoins(for track: AVAssetTrack) -> (crossfade: [BoundaryJoin], contiguous: [CMTime]) {
        guard let track = track as? AVCompositionTrack else { return ([], []) }
        let segments = track.segments.filter { $0.timeMapping.target.duration > .zero }
        var joins: [BoundaryJoin] = []
        var contiguous: [CMTime] = []
        for (outgoing, incoming) in zip(segments, segments.dropFirst()) {
            guard !outgoing.isEmpty, !incoming.isEmpty,
                  let outgoingURL = outgoing.sourceURL, let incomingURL = incoming.sourceURL else { continue }
            let target = outgoing.timeMapping.target
            let next = incoming.timeMapping.target
            guard abs((next.start - target.end).seconds) < 1e-6 else { continue }
            let sourceEnd = outgoing.timeMapping.source.end
            let sourceStart = incoming.timeMapping.source.start
            if outgoingURL == incomingURL, outgoing.sourceTrackID == incoming.sourceTrackID,
               abs((sourceStart - sourceEnd).seconds) < 1e-6 {
                contiguous.append(next.start)
                continue
            }
            let half = min(crossfadeHalfSeconds, target.duration.seconds * 0.45, next.duration.seconds * 0.45)
            guard half > 0 else { continue }
            joins.append(BoundaryJoin(join: next.start, halfSeconds: half,
                                      outgoingURL: outgoingURL, outgoingTrackID: outgoing.sourceTrackID,
                                      outgoingSourceEnd: sourceEnd,
                                      incomingURL: incomingURL, incomingTrackID: incoming.sourceTrackID,
                                      incomingSourceStart: sourceStart))
        }
        return (joins, contiguous)
    }

    /// Fades for gap edges and the timeline's ends, and overlapping crossfades at ripple joins whose
    /// source has audio on both sides of the cut. Joins without handles keep the dip fades.
    static func boundaryPlan(for track: AVAssetTrack) async throws -> BoundaryPlan {
        let fades = boundaryFades(for: track)
        guard !fades.isEmpty else { return .empty }
        let (joins, contiguous) = boundaryJoins(for: track)
        let atContiguousJoin: (BoundaryFade) -> Bool = { fade in
            contiguous.contains { time in
                fade.isFadeIn ? fade.timeRange.start == time : fade.timeRange.end == time
            }
        }
        var plan = BoundaryPlan()
        plan.fallbackFades = fades.filter { !atContiguousJoin($0) }
        plan.fades = plan.fallbackFades
        guard !joins.isEmpty else { return plan }
        var sources: [HandleSource] = []
        func source(_ url: URL, _ id: CMPersistentTrackID) async throws -> Int? {
            if let index = sources.firstIndex(where: { $0.url == url && $0.trackID == id }) { return index }
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTrack(withTrackID: id) else { return nil }
            let (range, formats) = try await track.load(.timeRange, .formatDescriptions)
            guard let stream = formats.first.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }),
                  stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else { return nil }
            sources.append(HandleSource(url: url, trackID: id, asset: asset, track: track, timeRange: range,
                                        sampleRate: stream.mSampleRate, channels: Int(stream.mChannelsPerFrame)))
            return sources.count - 1
        }
        var requests: [HandleRequest] = []
        for join in joins {
            guard let outgoing = try await source(join.outgoingURL, join.outgoingTrackID),
                  let incoming = try await source(join.incomingURL, join.incomingTrackID) else { continue }
            requests.append(HandleRequest(join: join, outgoing: outgoing, incoming: incoming))
        }
        // Handles mix into one rendered stream, so every source must share its format.
        guard let format = sources.first,
              sources.allSatisfy({ $0.sampleRate == format.sampleRate && $0.channels == format.channels })
        else { return plan }
        plan.sampleRate = format.sampleRate
        plan.channels = format.channels
        let crossfades = try await decodeCrossfades(requests, sources: sources, sampleRate: format.sampleRate,
                                                    channels: format.channels, on: MediaReaderQueue("audio.crossfade"))
        let crossed = crossfades.map(\.join)
        plan.crossfades = crossfades
        plan.fades = plan.fallbackFades.filter { fade in
            !crossed.contains(fade.isFadeIn ? fade.timeRange.start : fade.timeRange.end)
        }
        return plan
    }

    private struct HandleSource: @unchecked Sendable {
        let url: URL
        let trackID: CMPersistentTrackID
        let asset: AVAsset
        let track: AVAssetTrack
        let timeRange: CMTimeRange
        let sampleRate: Double
        let channels: Int
    }

    private struct HandleRequest: @unchecked Sendable {
        let join: BoundaryJoin
        let outgoing: Int
        let incoming: Int
    }


    private static func decodeCrossfades(_ requests: [HandleRequest], sources: [HandleSource], sampleRate: Double,
                                         channels: Int, on queue: isolated MediaReaderQueue) throws -> [BoundaryCrossfade] {
        var result: [BoundaryCrossfade] = []
        for request in requests {
            try Task.checkCancellation()
            let join = request.join
            let half = Int((join.halfSeconds * sampleRate).rounded(.down))
            guard half > 0,
                  let incomingStart = AudioExportRenderer.frameIndex(of: join.incomingSourceStart, rate: sampleRate),
                  let outgoingEnd = AudioExportRenderer.frameIndex(of: join.outgoingSourceEnd, rate: sampleRate)
            else { continue }
            // Handles sit on the same frame grid the composition renders: the incoming handle ends
            // on the frame before the incoming segment's first, the outgoing one starts on the frame
            // after the outgoing segment's last.
            guard let incoming = try decodeHandle(sources[request.incoming], firstFrame: incomingStart - Int64(half),
                                                  frames: half, sampleRate: sampleRate, channels: channels),
                  let outgoing = try decodeHandle(sources[request.outgoing], firstFrame: outgoingEnd,
                                                  frames: half, sampleRate: sampleRate, channels: channels)
            else { continue }
            result.append(BoundaryCrossfade(join: join.join, halfFrames: half, incoming: incoming, outgoing: outgoing))
        }
        return result.sorted { $0.join < $1.join }
    }

    static func time(ofFrame frame: Int64, rate: Double) -> CMTime {
        let scale = CMTimeScale(rate.rounded())
        return Double(scale) == rate ? CMTime(value: frame, timescale: scale)
            : CMTime(seconds: Double(frame) / rate, preferredTimescale: 1_000_000_000)
    }

    /// Decodes exactly `frames` of interleaved Float PCM starting at source frame `firstFrame`,
    /// or nil when the source has no audio there or its format differs from the plan.
    private static func decodeHandle(_ source: HandleSource, firstFrame: Int64, frames: Int,
                                     sampleRate: Double, channels: Int) throws -> [Float]? {
        guard firstFrame >= 0, frames > 0 else { return nil }
        let start = time(ofFrame: firstFrame, rate: sampleRate)
        let end = time(ofFrame: firstFrame + Int64(frames), rate: sampleRate)
        guard end <= source.timeRange.end, start >= source.timeRange.start else { return nil }
        let margin = CMTime(value: 1, timescale: 10)
        let reader = try AVAssetReader(asset: source.asset)
        reader.timeRange = CMTimeRange(start: max(.zero, start - margin), end: end + margin)
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: floatPCM)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var samples = [Float](repeating: 0, count: frames * channels)
        var filled = [Bool](repeating: false, count: frames)
        while let sample = output.copyNextSampleBuffer() {
            guard let description = sample.formatDescription,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  stream.mSampleRate == sampleRate, Int(stream.mChannelsPerFrame) == channels,
                  let position = AudioExportRenderer.frameIndex(of: sample.presentationTimeStamp, rate: sampleRate)
            else { return nil }
            let first = Int(position - firstFrame)
            if first >= frames { break }
            try sample.withAudioBufferList { buffers, _ in
                guard let buffer = buffers.first, Int(buffer.mNumberChannels) == channels,
                      let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let count = min(sample.numSamples, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size))
                let lower = max(0, -first)
                guard lower < count else { return }
                for frame in lower..<count {
                    let index = first + frame
                    guard index < frames else { break }
                    for channel in 0..<channels {
                        let value = data[frame * channels + channel]
                        samples[index * channels + channel] = value.isFinite ? value : 0
                    }
                    filled[index] = true
                }
            }
        }
        return filled.allSatisfy { $0 } ? samples : nil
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

    /// Applies `plan` to a rendered slice: crossfades when the slice matches the handles' format,
    /// otherwise the dip fades at every boundary.
    static func applyBoundaries(_ plan: BoundaryPlan, to buffers: UnsafeMutableAudioBufferListPointer,
                                frames: Int, start: CMTime, rate: Double) {
        guard !plan.isEmpty, frames > 0, start.isNumeric, rate > 0 else { return }
        let channels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard !plan.crossfades.isEmpty, rate == plan.sampleRate, channels == plan.channels else {
            applyBoundaryFades(plan.fallbackFades, to: buffers, frames: frames, start: start, rate: rate)
            return
        }
        applyBoundaryFades(plan.fades, to: buffers, frames: frames, start: start, rate: rate)
        applyCrossfades(plan.crossfades, channels: channels, to: buffers, frames: frames, start: start, rate: rate)
    }

    /// Equal-power overlap: before the join the composition holds the outgoing audio and the incoming
    /// handle fades in; after it the composition holds the incoming audio and the outgoing handle fades out.
    /// Joins and slices are placed on whole frames, so every slice of one stream agrees on each
    /// join's position. `crossfades` is ordered by join; only joins overlapping the slice are visited.
    static func applyCrossfades(_ crossfades: [BoundaryCrossfade], channels: Int,
                                to buffers: UnsafeMutableAudioBufferListPointer,
                                frames: Int, start: CMTime, rate: Double) {
        guard let sliceStart = AudioExportRenderer.frameIndex(of: start, rate: rate) else { return }
        func joinFrame(_ crossfade: BoundaryCrossfade) -> Int64 {
            AudioExportRenderer.frameIndex(of: crossfade.join, rate: rate) ?? 0
        }
        var lower = 0
        var upper = crossfades.count
        while lower < upper {
            let mid = (lower + upper) / 2
            let crossfade = crossfades[mid]
            if joinFrame(crossfade) + Int64(crossfade.halfFrames) <= sliceStart { lower = mid + 1 } else { upper = mid }
        }
        let sliceEnd = sliceStart + Int64(frames)
        for crossfade in crossfades[lower...] {
            let half = crossfade.halfFrames
            let absoluteJoin = joinFrame(crossfade)
            if absoluteJoin - Int64(half) >= sliceEnd { break }
            let join = Int(absoluteJoin - sliceStart)
            let first = max(0, join - half)
            let last = min(frames, join + half)
            guard first < last else { continue }
            let length = Double(2 * half)
            var channelBase = 0
            for buffer in buffers {
                let stride = Int(buffer.mNumberChannels)
                defer { channelBase += stride }
                guard stride > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let available = min(last, Int(buffer.mDataByteSize) / (stride * MemoryLayout<Float>.size))
                guard first < available else { continue }
                for frame in first..<available {
                    let position = frame - (join - half)
                    let progress = (Double(position) + 0.5) / length
                    let outgoingGain = Float(cos(progress * .pi / 2))
                    let incomingGain = Float(sin(progress * .pi / 2))
                    for lane in 0..<stride {
                        let channel = channelBase + lane
                        guard channel < channels else { continue }
                        let main = data[frame * stride + lane]
                        if position < half {
                            let other = crossfade.incoming[position * channels + channel]
                            data[frame * stride + lane] = main * outgoingGain + other * incomingGain
                        } else {
                            let other = crossfade.outgoing[(position - half) * channels + channel]
                            data[frame * stride + lane] = main * incomingGain + other * outgoingGain
                        }
                    }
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

    static func channelCount(of description: CMAudioFormatDescription?) -> Int? {
        guard let description,
              let channels = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mChannelsPerFrame,
              channels > 0 else { return nil }
        return Int(channels)
    }

    static func channelLabels(for description: CMAudioFormatDescription?) -> [AudioChannelLabel]? {
        guard let description, let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description) else {
            return nil
        }
        var layoutSize = 0
        guard let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize),
              layoutSize > 0 else { return nil }
        return AudioChannelLayoutLabels.labels(in: UnsafeRawBufferPointer(start: layout, count: layoutSize),
                                               channelCount: Int(stream.pointee.mChannelsPerFrame))
    }

    /// Builds the Denoise and Voice stages ahead of the tap's prepare callback, so model and unit
    /// loading stay off the render thread. Nil when the chain needs only the basic stages.
    private static func stages(for edits: AudioEdits, description: CMAudioFormatDescription?,
                               engines: AudioProcessor.Engines) -> AudioProcessorStages? {
        guard let description,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else { return nil }
        let channels = Int(stream.mChannelsPerFrame)
        let topology = engines.topology(for: edits, channels: channels)
        guard topology != .basic else { return nil }
        return AudioProcessorStages(topology: topology, sampleRate: stream.mSampleRate, channels: channels,
                                    voiceMode: edits.voiceMode)
    }

    static let floatPCM: [String: Int] = [
        AVFormatIDKey: Int(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: 1, AVLinearPCMIsBigEndianKey: 0, AVLinearPCMIsNonInterleaved: 0,
    ]



    /// The normalization gain for `track`: from `analysis` when it was measured for this delivery,
    /// otherwise measured now. Without a delivery the track's preview format is used.
    static func gain(for track: AVAssetTrack, asset: AVAsset, edits: AudioEdits, analysis: LoudnessAnalysis?,
                     delivery: AudioDeliveryFormat? = nil,
                     engines: AudioProcessor.Engines = .automatic, boundaries: BoundaryPlan? = nil) async throws -> Double {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return 1 }
        let resolved: AudioDeliveryFormat? = if let delivery { delivery } else {
            try await self.delivery(for: track, in: nil, ceilingDB: AudioTruePeak.defaultCeilingDB)
        }
        guard let resolved else { return 1 }
        if let measured = analysis?.gain(for: track.trackID, edits: edits, delivery: resolved) { return measured }
        let plan = if let boundaries { boundaries } else { try await boundaryPlan(for: track) }
        let labels = channelLabels(for: try await track.load(.formatDescriptions).first)
        let duration = try await asset.load(.duration)
        return try await measureTrack(track, asset: asset, edits: edits, delivery: resolved, channelLabels: labels,
                                      duration: duration, boundaries: plan, engines: engines).gain
    }

    /// Integrated loudness of the PCM the delivery's output stage produces for the full edits, the
    /// manual trim included, with `gain` as the normalization gain and the limiter at the delivery's
    /// ceiling. Nil when the programme reads below the absolute gate.
    static func deliveredLoudnessLUFS(of track: AVAssetTrack, asset: AVAsset, edits: AudioEdits, gain: Double,
                                      delivery: AudioDeliveryFormat,
                                      engines: AudioProcessor.Engines = .automatic, boundaries: BoundaryPlan? = nil,
                                      recordProgress: @escaping @Sendable () -> Void = {}) async throws -> Double? {
        let plan = if let boundaries { boundaries } else { try await boundaryPlan(for: track) }
        let labels = channelLabels(for: try await track.load(.formatDescriptions).first)
        let duration = try await asset.load(.duration)
        return try await meterDelivered(track, asset: asset, edits: edits, gain: gain, delivery: delivery,
                                        channelLabels: labels, duration: duration, boundaries: plan, engines: engines,
                                        recordProgress: recordProgress)
    }

    private static func meterDelivered(_ track: AVAssetTrack, asset: AVAsset, edits: AudioEdits, gain: Double,
                                       delivery: AudioDeliveryFormat, channelLabels: [AudioChannelLabel]?,
                                       duration: CMTime, boundaries: BoundaryPlan, engines: AudioProcessor.Engines,
                                       recordProgress: @Sendable () -> Void, on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.loudness.delivered"))
        throws -> Double? {
        try measurePass(track, asset: asset, edits: edits, normalizedGain: gain, delivery: delivery,
                        channelLabels: channelLabels,
                        endFrame: AudioExportRenderer.frameIndex(of: duration, rate: delivery.sampleRate),
                        boundaries: boundaries, engines: engines, recordProgress: recordProgress)?.integratedLUFS
    }

    private static func measureTrack(_ track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                                     delivery: AudioDeliveryFormat, channelLabels: [AudioChannelLabel]?,
                                     duration: CMTime, boundaries: BoundaryPlan,
                                     engines: AudioProcessor.Engines,
                                     on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.loudness"))
        throws -> (gain: Double, integratedLUFS: Double?) {
        let source = edits.loudnessSource
        let target = edits.resolvedLoudnessTarget.lufs
        func pass(_ edits: AudioEdits, normalizedGain: Double? = nil) throws -> AudioLoudnessMeter? {
            try measurePass(track, asset: asset, edits: edits, normalizedGain: normalizedGain, delivery: delivery,
                            channelLabels: channelLabels,
                            endFrame: AudioExportRenderer.frameIndex(of: duration, rate: delivery.sampleRate),
                            boundaries: boundaries, engines: engines)
        }
        let measured = try pass(source)
        var reference = measured
        // A very quiet signal can fall below the absolute gate with the expander enabled.
        // Estimate an initial boost before expansion in that case, then measure again at output level.
        if measured?.integratedLUFS == nil, source.noiseReduction > 0 {
            var unexpanded = source
            unexpanded.noiseReduction = 0
            reference = try pass(unexpanded)
        }
        guard let initial = reference, initial.integratedLUFS != nil else { return (1, nil) }
        var gain = initial.normalizationGain(targetLUFS: target)
        let ceiling = pow(10.0, delivery.limiterCeilingDB / 20.0)
        // Leave headroom in the fast-path check for the limiter's true-peak detector.
        if source.noiseReduction > 0 || source.voiceMode != .off || initial.peak * gain > ceiling * 0.8 {
            var bestGain = gain
            var bestError = Double.infinity
            for _ in 0..<4 {
                guard let rendered = try pass(source, normalizedGain: gain),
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

    /// One pass through the delivery's pipeline: the reader converts to the delivered rate with
    /// the cut fades applied, and the export renderer runs the chain, compensates its latency and
    /// maps the channels. The meter reads exactly the frames the writer would receive: the export
    /// ends its session at the asset's duration, so frames from `endFrame` on are not measured.
    private static func measurePass(_ track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                                    normalizedGain: Double?, delivery: AudioDeliveryFormat,
                                    channelLabels: [AudioChannelLabel]?, endFrame: Int64?, boundaries: BoundaryPlan,
                                    engines: AudioProcessor.Engines,
                                    recordProgress: @Sendable () -> Void = {}) throws -> AudioLoudnessMeter? {
        let renderer = try AudioExportRenderer(edits: edits, gain: normalizedGain ?? 1, delivery: delivery,
                                               channelLabels: channelLabels, limits: normalizedGain != nil,
                                               engines: engines)
        var meter = AudioLoudnessMeter(rate: delivery.sampleRate, channels: renderer.outputChannels,
                                       channelWeights: renderer.outputWeights)
        var next: Int64?
        var received = false
        let channels = renderer.outputChannels
        let sink: AudioExportRenderer.Sink = { samples, start in
            var frames = samples.count / channels
            if let endFrame { frames = max(0, min(frames, Int(endFrame - start))) }
            guard frames > 0 else { return }
            // A run that starts later than the previous one ended leaves silence in the delivered timeline.
            if let next, start > next { try meter.appendSilence(frames: Int(start - next)) }
            meter.append(samples.baseAddress, frames: frames, channels: channels)
            next = start + Int64(frames)
            received = true
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: delivery.decodeSettings)
        let boundaryMix = try boundaryMix(for: track, plan: boundaries)
        output.audioMix = boundaryMix?.mix
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not decode this audio track.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start audio decoding.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = output.copyNextSampleBuffer() else { return false }
            try renderer.render(sample, into: sink)
            recordProgress()
            return true
        }) {}
        if let error = reader.error { throw error }
        try boundaryMix?.monitor.check()
        try renderer.finish(into: sink)
        return received ? meter : nil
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
}

/// Processing state for one validated tap format. Owned by the tap between prepare and unprepare.
final class AudioTapFormat {
    let rate: Double
    let channels: Int
    /// One buffer per channel when true, otherwise one interleaved buffer.
    let planar: Bool
    let maxFrames: Int
    /// Frames each channel of `storage` holds: a full slice plus the chain's latency.
    let capacity: Int
    let storage: UnsafeMutablePointer<Float>
    let view: UnsafeMutableAudioBufferListPointer

    /// Nil unless `format` is packed native Float32 linear PCM.
    init?(_ format: AudioStreamBasicDescription, maxFrames: Int, latency: Int) {
        let float = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bigEndian = format.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let channels = Int(format.mChannelsPerFrame)
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytesPerFrame = Int(format.mBytesPerFrame)
        guard format.mFormatID == kAudioFormatLinearPCM, float, !bigEndian, format.mBitsPerChannel == 32,
              format.mSampleRate.isFinite, format.mSampleRate > 0, channels > 0,
              bytesPerFrame == (planar ? 4 : 4 * channels), maxFrames > 0 else { return nil }
        rate = format.mSampleRate
        self.channels = channels
        self.planar = planar
        self.maxFrames = maxFrames
        capacity = maxFrames + max(0, latency)
        storage = .allocate(capacity: capacity * channels)
        storage.initialize(repeating: 0, count: capacity * channels)
        view = AudioBufferList.allocate(maximumBuffers: planar ? channels : 1)
    }

    deinit {
        storage.deinitialize(count: capacity * channels)
        storage.deallocate()
        free(view.unsafeMutablePointer)
    }

    /// Whether `buffers` has this format's layout.
    func matches(_ buffers: UnsafeMutableAudioBufferListPointer) -> Bool {
        planar ? buffers.count == channels && buffers.allSatisfy { $0.mNumberChannels == 1 }
            : buffers.count == 1 && Int(buffers[0].mNumberChannels) == channels
    }

    /// Points `view` at `frames` of storage starting at frame `offset`.
    func region(offset: Int, frames: Int) -> UnsafeMutableAudioBufferListPointer {
        if planar {
            for channel in 0..<channels {
                view[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                                            mData: UnsafeMutableRawPointer(storage + channel * capacity + offset))
            }
        } else {
            view[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4),
                                  mData: UnsafeMutableRawPointer(storage + offset * channels))
        }
        return view
    }

    func clear(offset: Int, frames: Int) {
        guard frames > 0 else { return }
        if planar {
            for channel in 0..<channels { (storage + channel * capacity + offset).update(repeating: 0, count: frames) }
        } else {
            (storage + offset * channels).update(repeating: 0, count: frames * channels)
        }
    }

    /// The storage as the preview renderer writes it.
    var sliceStorage: AudioPreviewRenderer.SliceStorage {
        AudioPreviewRenderer.SliceStorage(base: storage, planar: planar, channels: channels, channelStride: capacity)
    }

    /// Copies up to `frames` from storage at `offset` into `output`, or points output buffers without
    /// memory at storage. Returns the frames delivered: the whole frames every lane with its own memory
    /// can hold, so each lane holds valid audio for every frame the tap reports.
    @discardableResult
    func deliver(offset: Int, frames: Int, to output: UnsafeMutableAudioBufferListPointer) -> Int {
        var deliverable = max(0, frames)
        for buffer in output where buffer.mData != nil {
            let bytesPerFrame = 4 * max(1, Int(buffer.mNumberChannels))
            deliverable = min(deliverable, Int(buffer.mDataByteSize) / bytesPerFrame)
        }
        let source = region(offset: offset, frames: deliverable)
        for index in 0..<min(output.count, source.count) {
            let bytes = Int(source[index].mDataByteSize)
            if let destination = output[index].mData {
                destination.copyMemory(from: source[index].mData!, byteCount: bytes)
            } else {
                output[index].mData = source[index].mData
            }
            output[index].mDataByteSize = UInt32(bytes)
        }
        return deliverable
    }
}

/// The source pull a tap makes, as `MTAudioProcessingTapGetSourceAudio` provides it.
struct AudioTapPull {
    var status: OSStatus = noErr
    var frames = 0
    var flags: MTAudioProcessingTapFlags = 0
    var timeRange = CMTimeRange.invalid
}

/// What a processing preview tap renders ahead from: the same track, read by its own reader.
struct AudioPreviewSource: @unchecked Sendable {
    /// The track's channel layout, used when the tap's channel count matches `layoutChannels`.
    let layout: Data?
    let layoutChannels: Int?
    /// A feed of the track at the tap's rate and channel count.
    let makeFeed: (_ rate: Double, _ channels: Int) -> AudioPreviewFeed

    static func track(_ track: AVAssetTrack, of asset: AVAsset, duration: CMTime,
                      description: CMAudioFormatDescription?, boundaries: AudioEditing.BoundaryPlan) -> Self {
        let layout = description.flatMap(AudioDeliveryFormat.layoutData(of:))
        let layoutChannels = AudioEditing.channelCount(of: description)
        return AudioPreviewSource(layout: layout, layoutChannels: layoutChannels) { rate, channels in
            AudioPreviewAssetFeed(asset: asset, track: track, duration: duration, rate: rate, channels: channels,
                                  layout: layoutChannels == channels ? layout : nil) {
                try AudioEditing.boundaryMix(for: track, plan: boundaries).map { ($0.mix, $0.monitor.check) }
            }
        }
    }
}

/// The preview and export audio tap. Preview runs the whole chain; the export reader's tap applies
/// only the timeline's fades and crossfades.
///
/// A tap sees one slice per callback and nothing after it: a request for more frames than the
/// callback asked for is capped at the slice, or fails with no audio on a post-effects tap that
/// converts the rate, and a second request returns the same slice again. With a preview source the
/// tap is a pre-effects tap, whose slices carry their exact timeline position, and an
/// `AudioPreviewRenderer` runs the export renderer on a separate reader of the same track ahead of
/// the player. Each slice then plays the processed audio of exactly its timeline interval, from the
/// first frame after a start or seek through the chain's drained tail at the end. Frames the renderer
/// has not produced in time play from the tap's own source, with the cut fades, gain and a safety
/// clamp, crossfaded with the processed audio beside them, and are counted in `previewStats`.
/// Without a source the chain runs in the callback and its output trails by `latencySeconds`.
/// Formats other than packed Float32 play unprocessed and are reported through `issue`.
final class AudioPlayerTap: @unchecked Sendable {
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

    /// Runs the export renderer for the preview renderer, applying parameter changes between buffers.
    private final class PreviewChain: AudioPreviewChain {
        let renderer: AudioExportRenderer
        let parameters: OSAllocatedUnfairLock<ParameterState>
        var applied: UInt64

        init(renderer: AudioExportRenderer, parameters: OSAllocatedUnfairLock<ParameterState>, applied: UInt64) {
            self.renderer = renderer
            self.parameters = parameters
            self.applied = applied
        }

        var channels: Int { renderer.sourceChannels }
        var latencyFrames: Int { renderer.latencyFrames }

        func restart() { renderer.restart() }

        func refreshParameters() {
            let latest = parameters.withLock { $0 }
            guard latest.version != applied else { return }
            applied = latest.version
            renderer.update(edits: latest.edits, gain: latest.gain)
        }

        func render(_ samples: UnsafeBufferPointer<Float>, at start: Int64, into sink: AudioPreviewSink) throws {
            try renderer.render(samples, at: start) { try sink($0, $1, self.renderer.takeReading()) }
        }

        func finish(into sink: AudioPreviewSink) throws {
            try renderer.finish { try sink($0, $1, self.renderer.takeReading()) }
        }
    }

    private let parameterLock: OSAllocatedUnfairLock<ParameterState>
    private let meterLock = OSAllocatedUnfairLock(initialState: MeterState())
    private let latencyLock = OSAllocatedUnfairLock(initialState: 0.0)
    private let issueLock = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let enginesLock = OSAllocatedUnfairLock<AudioCleanupEngines?>(initialState: nil)
    private let rendererLock = OSAllocatedUnfairLock<AudioPreviewRenderer?>(initialState: nil)
    private let meterOutput: Bool
    let processes: Bool
    private let boundaries: AudioEditing.BoundaryPlan
    private let channelLabels: [AudioChannelLabel]?
    /// Built off the render thread for the track's native format. The tap's prepare callback reuses
    /// them when the processing format matches and otherwise builds the same topology for it.
    private let prebuiltStages: AudioProcessorStages?
    private let topology: AudioProcessor.Topology
    private let channelCount: Int?
    private let previewSource: AudioPreviewSource?
    /// For readers, which drive the tap faster than real time: wait for the renderer, within each
    /// slice's duration. The player's thread never waits.
    private let waitsForRenderer: Bool
    /// Overrides the wait per slice, in seconds, for tests that drive the tap without a deadline.
    var rendererWaitLimit: Double?
    private var appliedVersion: UInt64 = 0
    private var processor: AudioProcessor?
    /// Valid only between a successful prepare and the next unprepare.
    private(set) var format: AudioTapFormat?

    // Owned by the tap between prepare and unprepare.
    private var renderer: AudioPreviewRenderer?
    private var renderScratch: UnsafeMutablePointer<Float>?
    private var renderScratchCount = 0
    private var sourceWasLast = false
    private var sourceGain: Float = 1
    private var sourceMutes: (left: Bool, right: Bool) = (false, false)
    private var reportedPullFailure = false

    private init(edits: AudioEdits, gain: Double, boundaries: AudioEditing.BoundaryPlan,
                 channelLabels: [AudioChannelLabel]?, channels: Int?, meterOutput: Bool, stages: AudioProcessorStages?,
                 processes: Bool, previewSource: AudioPreviewSource?, waitsForRenderer: Bool) {
        self.parameterLock = OSAllocatedUnfairLock(initialState: ParameterState(edits: edits, gain: gain, version: 1))
        self.meterOutput = meterOutput
        self.processes = processes
        self.boundaries = boundaries
        self.channelLabels = channelLabels
        self.prebuiltStages = stages
        self.topology = stages?.topology ?? .basic
        self.channelCount = stages?.channels ?? channels ?? channelLabels?.count
        self.previewSource = processes ? previewSource : nil
        self.waitsForRenderer = waitsForRenderer
    }

    deinit {
        renderer?.stop()
        freeScratch()
    }

    func accommodates(_ edits: AudioEdits) -> Bool {
        guard processes, let channelCount else { return true }
        return topology.accommodates(edits, channels: channelCount)
    }

    var latencySeconds: Double { latencyLock.withLock { $0 } }
    var issue: String? { issueLock.withLock { $0 } ?? rendererLock.withLock { $0?.issue } }
    var preparedEngines: AudioCleanupEngines? { enginesLock.withLock { $0 } }
    /// How the renderer kept up with the player, while one is prepared.
    var previewStats: AudioPreviewRenderer.Stats? { rendererLock.withLock { $0?.stats } }
    /// Runs the renderer started: the first slice, and each seek or jump outside the rendered audio.
    var restarts: Int { previewStats?.runs ?? 0 }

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

    static func makeWithClient(edits: AudioEdits, gain: Double, boundaries: AudioEditing.BoundaryPlan,
                               channelLabels: [AudioChannelLabel]?, channels: Int?, meterOutput: Bool,
                               stages: AudioProcessorStages?, processes: Bool = true,
                               previewSource: AudioPreviewSource? = nil, waitsForRenderer: Bool = false)
        throws -> (tap: MTAudioProcessingTap, client: AudioPlayerTap) {
        let client = makeClient(edits: edits, gain: gain, boundaries: boundaries, channelLabels: channelLabels,
                                channels: channels, meterOutput: meterOutput, stages: stages, processes: processes,
                                previewSource: previewSource, waitsForRenderer: waitsForRenderer)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(client).toOpaque(),
            init: { _, clientInfo, storage in
                guard let clientInfo else { return }
                storage.pointee = Unmanaged<AudioPlayerTap>.fromOpaque(clientInfo).retain().toOpaque()
            },
            finalize: { tap in Unmanaged<AudioPlayerTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, maxFrames, format in
                AudioPlayerTap.client(for: tap).prepare(maxFrames: Int(maxFrames), format: format.pointee)
            },
            unprepare: { tap in AudioPlayerTap.client(for: tap).unprepare() },
            process: { tap, frames, _, buffers, received, flags in
                let client = AudioPlayerTap.client(for: tap)
                let output = UnsafeMutableAudioBufferListPointer(buffers)
                let produced = client.process(frames: Int(frames), output: output, flags: flags) { count, list in
                    var pull = AudioTapPull()
                    var got: CMItemCount = 0
                    pull.status = MTAudioProcessingTapGetSourceAudio(tap, CMItemCount(count), list.unsafeMutablePointer,
                                                                     &pull.flags, &pull.timeRange, &got)
                    pull.frames = pull.status == noErr ? Int(got) : 0
                    return pull
                }
                received.pointee = CMItemCount(produced)
            }
        )
        // Pre-effects slices carry their exact timeline position, which the renderer serves by;
        // post-effects time ranges follow the player's clock and drift from the samples.
        let placement = client.previewSource != nil ? kMTAudioProcessingTapCreationFlag_PreEffects
            : kMTAudioProcessingTapCreationFlag_PostEffects
        var tap: MTAudioProcessingTap?
        let result = withExtendedLifetime(client) {
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, placement, &tap)
        }
        guard result == noErr, let tap else { throw LuttyError.message("Could not set up audio effects.") }
        return (tap, client)
    }

    /// A client without an `MTAudioProcessingTap`, driven through `prepare`, `process` and `unprepare`.
    static func makeClient(edits: AudioEdits, gain: Double, boundaries: AudioEditing.BoundaryPlan,
                           channelLabels: [AudioChannelLabel]?, channels: Int?, meterOutput: Bool,
                           stages: AudioProcessorStages?, processes: Bool = true,
                           previewSource: AudioPreviewSource? = nil, waitsForRenderer: Bool = false) -> AudioPlayerTap {
        AudioPlayerTap(edits: edits, gain: gain, boundaries: boundaries, channelLabels: channelLabels,
                       channels: channels, meterOutput: meterOutput, stages: stages, processes: processes,
                       previewSource: previewSource, waitsForRenderer: waitsForRenderer)
    }

    private static func client(for tap: MTAudioProcessingTap) -> AudioPlayerTap {
        Unmanaged<AudioPlayerTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    // MARK: Callbacks

    /// Invalidates every prepared value first, so a format that fails validation never reuses an older one.
    func prepare(maxFrames: Int, format pcm: AudioStreamBasicDescription) {
        unprepare()
        guard let format = AudioTapFormat(pcm, maxFrames: maxFrames, latency: 0) else {
            issueLock.withLock { $0 = "This audio format plays without adjustments." }
            return
        }
        var issue: String?
        var processor: AudioProcessor?
        var renderer: AudioPreviewRenderer?
        var latency = 0
        var engines: AudioCleanupEngines?
        if processes {
            let snapshot = parameterLock.withLock { $0 }
            appliedVersion = snapshot.version
            let channels = format.channels
            let stages: AudioProcessorStages? = if let prebuilt = prebuiltStages,
                prebuilt.sampleRate == format.rate, prebuilt.channels == channels {
                prebuilt
            } else if topology != .basic {
                AudioProcessorStages(topology: topology, sampleRate: format.rate, channels: channels,
                                     voiceMode: snapshot.edits.voiceMode)
            } else {
                nil
            }
            // Crossfades can raise peaks with neutral edits, so they keep the limiter engaged.
            let crossfades = !boundaries.crossfades.isEmpty
            let limits = meterOutput || !snapshot.edits.isNeutral || topology != .basic || crossfades
            if let previewSource {
                do {
                    let layout = previewSource.layoutChannels == channels ? previewSource.layout : nil
                    let delivery = AudioDeliveryFormat(sampleRate: format.rate, sourceChannels: channels,
                                                       outputChannels: channels,
                                                       ceilingDB: AudioTruePeak.defaultCeilingDB,
                                                       sourceLayout: layout, aac: nil)
                    let chain = try AudioExportRenderer(edits: snapshot.edits, gain: snapshot.gain, delivery: delivery,
                                                        channelLabels: channelLabels, limits: limits,
                                                        limitsAlways: crossfades, engines: .basic, stages: stages,
                                                        failsOnVoiceError: false)
                    chain.measuresOutput = meterOutput
                    // An asset reader can consume several render blocks in one decode call. Prime
                    // its ring before the first callback while keeping the player's lead short.
                    let readerLead = waitsForRenderer ? Int(min(96_000, format.rate * 2)) : 0
                    let preview = AudioPreviewRenderer(channels: channels, maxFrames: maxFrames,
                                                       latencyFrames: chain.latencyFrames, minimumLead: readerLead)
                    preview.start(feed: previewSource.makeFeed(format.rate, channels),
                                  chain: PreviewChain(renderer: chain, parameters: parameterLock,
                                                      applied: snapshot.version),
                                  initialFrame: 0)
                    if waitsForRenderer { preview.waitUntilReady(frames: preview.lead, timeout: 2) }
                    renderer = preview
                    latency = chain.latencyFrames
                    engines = AudioCleanupEngines(neuralDenoise: chain.usesNeuralDenoise,
                                                  voiceIsolation: chain.usesVoiceIsolation)
                } catch {
                    issue = "Preview plays without adjustments: \(error.localizedDescription)"
                }
            } else {
                let chain = AudioProcessor(edits: snapshot.edits, rate: format.rate, channels: channels,
                                           normalizedGain: snapshot.gain, applyLimiter: limits,
                                           limitsAlways: crossfades, channelLabels: channelLabels, stages: stages)
                latency = chain.latencyFrames
                engines = AudioCleanupEngines(neuralDenoise: chain.usesNeuralDenoise,
                                              voiceIsolation: chain.usesVoiceIsolation)
                processor = chain
            }
            updateSourceTreatment(snapshot)
        }
        let preparedIssue = issue
        let preparedRenderer = renderer
        issueLock.withLock { $0 = preparedIssue }
        self.format = format
        self.processor = processor
        self.renderer = preparedRenderer
        rendererLock.withLock { $0 = preparedRenderer }
        if renderer != nil {
            renderScratchCount = maxFrames * format.channels
            renderScratch = .allocate(capacity: renderScratchCount)
            renderScratch?.initialize(repeating: 0, count: renderScratchCount)
        }
        if let engines {
            let seconds = Double(latency) / format.rate
            latencyLock.withLock { $0 = seconds }
            enginesLock.withLock { $0 = engines }
        }
    }

    func unprepare() {
        renderer?.stop()
        renderer = nil
        rendererLock.withLock { $0 = nil }
        freeScratch()
        format = nil
        processor = nil
        sourceWasLast = false
        reportedPullFailure = false
        latencyLock.withLock { $0 = 0 }
        enginesLock.withLock { $0 = nil }
    }

    private func freeScratch() {
        guard let renderScratch else { return }
        renderScratch.deinitialize(count: renderScratchCount)
        renderScratch.deallocate()
        self.renderScratch = nil
        renderScratchCount = 0
    }

    /// Fills `output` with `frames` of the timeline and returns the frame count produced.
    /// `pull` reads source audio into a buffer list, as `MTAudioProcessingTapGetSourceAudio` does.
    func process(frames: Int, output: UnsafeMutableAudioBufferListPointer,
                 flags: UnsafeMutablePointer<MTAudioProcessingTapFlags>,
                 pull: (Int, UnsafeMutableAudioBufferListPointer) -> AudioTapPull) -> Int {
        guard let format, format.matches(output), frames <= format.maxFrames else {
            // Pass the source through untouched.
            let source = pull(frames, output)
            flags.pointee = source.flags
            if self.format != nil {
                issueLock.withLock { $0 = "The audio slice does not match its prepared format." }
            }
            return source.frames
        }
        guard processes, renderer != nil || processor != nil else {
            let source = pull(frames, output)
            flags.pointee = source.flags
            guard source.status == noErr else { return 0 }
            AudioEditing.applyBoundaries(boundaries, to: output, frames: source.frames,
                                         start: source.timeRange.start, rate: format.rate)
            return source.frames
        }
        // Exactly the callback's frames: a larger request is capped or fails, and a second one repeats this slice.
        let source = read(frames, format: format, pull: pull)
        flags.pointee = source.flags
        guard source.status == noErr else {
            if !reportedPullFailure {
                reportedPullFailure = true
                let status = source.status
                _ = issueLock.withLockIfAvailable { $0 = "The player supplied no audio (error \(status))." }
            }
            return 0
        }
        guard source.frames > 0 else { return 0 }
        if let renderer {
            renderAhead(renderer, source: source, format: format)
        } else {
            renderInCallback(source: source, format: format)
        }
        return format.deliver(offset: 0, frames: source.frames, to: output)
    }

    /// Replaces the slice with the renderer's processed audio of the same timeline frames.
    private func renderAhead(_ renderer: AudioPreviewRenderer, source: AudioTapPull, format: AudioTapFormat) {
        let range = source.timeRange
        let start = range.start.isNumeric ? AudioExportRenderer.frameIndex(of: range.start, rate: format.rate) : nil
        guard let start, range.duration.isNumeric, range.duration > .zero, let renderScratch else {
            // The player sends silence without a timeline span while it starts or completes a seek;
            // its time is where the next slice will start.
            if let start { renderer.expect(start) }
            return
        }
        if let latest = parameterLock.withLockIfAvailable({ $0 }) { updateSourceTreatment(latest) }
        // A reader bypasses a tap whose callback takes longer than its slice lasts.
        let deadline = waitsForRenderer
            ? CACurrentMediaTime() + (rendererWaitLimit ?? 0.8 * Double(source.frames) / format.rate) : nil
        renderer.fill(format.sliceStorage, frames: source.frames, start: start,
                      newStream: source.flags & kMTAudioProcessingTapFlag_StartOfStream != 0,
                      scratch: renderScratch, sourceWasLast: &sourceWasLast, deadline: deadline,
                      treatSource: { offset, count in
                          treatSource(format: format, offset: offset, count: count, start: start + Int64(offset))
                      },
                      meter: { reading in
                          guard meterOutput else { return }
                          var reading = reading
                          let now = CACurrentMediaTime()
                          reading.timestamp = now
                          publish(reading, now: now)
                      })
    }

    /// Without a source the chain processes the slice in place; its output trails by its latency.
    private func renderInCallback(source: AudioTapPull, format: AudioTapFormat) {
        let latest = parameterLock.withLockIfAvailable { state -> ParameterState? in
            guard state.version != appliedVersion else { return nil }
            return state
        }
        if let latest = latest ?? nil {
            appliedVersion = latest.version
            processor?.update(edits: latest.edits, normalizedGain: latest.gain)
        }
        if source.flags & kMTAudioProcessingTapFlag_StartOfStream != 0 { processor?.reset() }
        let region = format.region(offset: 0, frames: source.frames)
        if meterOutput {
            let now = CACurrentMediaTime()
            if let reading = processor?.processWithMeter(region, frames: source.frames, timestamp: now) {
                publish(reading, now: now)
            }
        } else {
            processor?.process(region, frames: source.frames)
        }
    }

    private func updateSourceTreatment(_ state: ParameterState) {
        let edits = state.edits
        sourceGain = edits.silencesTrack ? 0 : Float(pow(10, edits.gainDB / 20) * state.gain)
        sourceMutes = (edits.leftMuted, edits.rightMuted)
    }

    /// Frames the renderer could not supply play from the source with the cut fades, the gain and
    /// channel mutes, clamped to the ceiling's sample level.
    private func treatSource(format: AudioTapFormat, offset: Int, count: Int, start: Int64) {
        guard count > 0 else { return }
        AudioEditing.applyBoundaries(boundaries, to: format.region(offset: offset, frames: count), frames: count,
                                     start: AudioEditing.time(ofFrame: start, rate: format.rate), rate: format.rate)
        let ceiling = Float(AudioLoudnessMeter.limiterCeilingLinear)
        let storage = format.sliceStorage
        for channel in 0..<format.channels {
            let muted = format.channels == 2 && (channel == 0 ? sourceMutes.left : sourceMutes.right)
            let gain = muted ? 0 : sourceGain
            for frame in offset..<(offset + count) {
                let sample = storage.pointer(frame, channel)
                sample.pointee = min(ceiling, max(-ceiling, sample.pointee * gain))
            }
        }
    }

    /// Pulls up to `frames` into storage, applies the cut fades, and silences anything not supplied.
    private func read(_ frames: Int, format: AudioTapFormat,
                      pull: (Int, UnsafeMutableAudioBufferListPointer) -> AudioTapPull) -> AudioTapPull {
        var result = pull(frames, format.region(offset: 0, frames: frames))
        if result.status != noErr { result.frames = 0 }
        result.frames = min(max(0, result.frames), frames)
        // The renderer applies the cut fades to its own reader; the source needs them only in place.
        if renderer == nil, result.frames > 0 {
            AudioEditing.applyBoundaries(boundaries, to: format.region(offset: 0, frames: result.frames),
                                         frames: result.frames, start: result.timeRange.start, rate: format.rate)
        }
        format.clear(offset: result.frames, frames: frames - result.frames)
        return result
    }

    private func publish(_ reading: AudioMeterReading, now: Double) {
        meterLock.withLockIfAvailable { state in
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
}
