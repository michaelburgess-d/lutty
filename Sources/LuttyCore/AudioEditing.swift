import Accelerate
@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import LuttyFoundation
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
        fileprivate let retimed: RetimedPlayback?

        package init(_ asset: AVAsset) {
            self.asset = asset
            retimed = nil
        }

        /// The caller owns carrier assembly and installs the returned mix before playing it.
        /// Each mapped carrier track supplies unscaled, continuous slices on the edited clock,
        /// at the original track's rate and layout. Its slices must cover the edited timeline
        /// wherever PCM may be audible, including after holds, gaps and track leads.
        package init(retimedCarrier: AVAsset, original: AVAsset, snappedSegments: [TimelineSegment],
                     transitions: [ResolvedTransitionSpan] = [],
                     originalTracksByCarrierID: [CMPersistentTrackID: AVAssetTrack]) {
            asset = retimedCarrier
            retimed = RetimedPlayback(original: original, segments: snappedSegments, transitions: transitions,
                                      tracks: originalTracksByCarrierID)
        }
    }

    fileprivate struct RetimedPlayback: @unchecked Sendable {
        let id = UUID()
        let original: AVAsset
        let segments: [TimelineSegment]
        let transitions: [ResolvedTransitionSpan]
        let tracks: [CMPersistentTrackID: AVAssetTrack]

        func track(for carrierID: CMPersistentTrackID, levels: ShotLevels) async throws -> RetimedPlaybackTrack {
            guard let track = tracks[carrierID] else {
                throw LuttyError.message("The playback carrier has no original audio track.")
            }
            guard let description = try await track.load(.formatDescriptions).first,
                  let delivery = AudioDeliveryFormat.preview(of: description) else {
                throw AudioPreviewFeedError.unexpectedLayout
            }
            let range = try await track.load(.timeRange)
            let input = try RetimedAudioExportInput(asset: original, track: track, segments: segments,
                                                    trackRange: range, sampleRate: delivery.sampleRate,
                                                    transitions: transitions, levels: levels)
            return RetimedPlaybackTrack(input: input, delivery: delivery, description: description)
        }
    }

    fileprivate struct RetimedPlaybackTrack: @unchecked Sendable {
        let input: RetimedAudioExportInput
        let delivery: AudioDeliveryFormat
        let description: CMAudioFormatDescription
    }

    /// `transitions` are those of a clip without speed changes. A retimed carrier already holds its own. `levels` are
    /// the shots' volumes now, whatever the source was built with. `measuredGain` is a retimed source's normalization
    /// gain when the caller has measured it for its own delivery.
    package static func playbackSession(for source: PlaybackSource, edits: AudioEdits, levels: ShotLevels,
                                        analysis: LoudnessAnalysis?, measuredGain: Double? = nil, waitsForRenderer: Bool = false,
                                        startingAt: CMTime = .zero, transitions: [ResolvedTransitionSpan] = [])
        async throws -> (mix: AVAudioMix, session: PlaybackSession)? {
        if let retimed = source.retimed {
            return try await playbackSession(for: source.asset, retimed: retimed, edits: edits, levels: levels, analysis: analysis,
                                             measuredGain: measuredGain, waitsForRenderer: waitsForRenderer, startingAt: startingAt)
        }
        return try await playbackSession(for: source.asset, edits: edits, levels: levels, analysis: analysis,
                                         waitsForRenderer: waitsForRenderer, transitions: transitions)
    }

    /// `transitions` are those of a clip without speed changes, so the preview's gain is the one its export uses.
    package static func measureLoudness(for source: PlaybackSource, edits: AudioEdits, levels: ShotLevels,
                                        transitions: [ResolvedTransitionSpan] = []) async throws -> LoudnessAnalysis? {
        if let retimed = source.retimed {
            return try await measurePlaybackLoudness(for: source.asset, retimed: retimed, edits: edits, levels: levels)
        }
        return try await measureLoudness(for: source.asset, edits: edits, transitions: transitions, levels: levels)
    }

    /// Manual gain is a trim on top of the normalization gain and can reuse this analysis.
    /// An analysis is keyed by the asset, the edits that shape loudness, and for each track the
    /// delivered rate, channel count and true-peak ceiling it was measured in.
    public struct LoudnessAnalysis: Sendable {
        fileprivate let asset: AnalyzedAsset
        fileprivate let source: AudioEdits
        /// Transitions change what is heard at a join, and so the gain.
        fileprivate var transitions: [ResolvedTransitionSpan] = []
        /// The shots' volumes change the balance that is measured.
        fileprivate let levels: ShotLevels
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
        package func matches(_ asset: AVAsset, edits: AudioEdits, transitions: [ResolvedTransitionSpan] = [],
                             levels: ShotLevels = .none) -> Bool {
            matchesPlayback(asset, edits: edits, retimedID: nil, transitions: transitions, levels: levels)
        }

        package func matches(_ source: PlaybackSource, edits: AudioEdits, levels: ShotLevels,
                             transitions: [ResolvedTransitionSpan] = []) -> Bool {
            matchesPlayback(source.asset, edits: edits, retimedID: source.retimed?.id, transitions: transitions,
                            levels: levels)
        }

        fileprivate func matchesPlayback(_ asset: AVAsset, edits: AudioEdits, retimedID: UUID?,
                                         transitions: [ResolvedTransitionSpan], levels: ShotLevels) -> Bool {
            isPreview && self.asset.reference === asset && self.asset.retimedID == retimedID
                && source == edits.loudnessSource && self.levels == levels
                && (retimedID != nil || self.transitions == transitions)
        }

        /// Whether this analysis was measured for these deliveries.
        func matches(_ asset: AVAsset, edits: AudioEdits, deliveries: [CMPersistentTrackID: AudioDeliveryFormat]) -> Bool {
            self.asset.reference === asset && self.asset.retimedID == nil && source == edits.loudnessSource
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
        private let transitions: [ResolvedTransitionSpan]
        private let liveLevels: LiveShotLevels
        /// First failure encountered while loading voice replacements for preview, if any.
        public let voiceReplacementFailure: VoiceReplacementError?
        /// The loudness settings the taps' normalisation gain belongs to. Nil without one.
        private let normalized: OSAllocatedUnfairLock<AudioEdits?>

        fileprivate init(asset: AVAsset, taps: [CMPersistentTrackID: AudioPlayerTap],
                         primaryTrackID: CMPersistentTrackID?, retimedID: UUID? = nil,
                         transitions: [ResolvedTransitionSpan] = [], liveLevels: LiveShotLevels, edits: AudioEdits,
                         voiceReplacementFailure: VoiceReplacementError? = nil) {
            self.liveLevels = liveLevels
            self.voiceReplacementFailure = voiceReplacementFailure
            normalized = OSAllocatedUnfairLock(
                initialState: edits.normalizeLoudness && !edits.silencesTrack ? edits.loudnessSource : nil)
            self.asset = AnalyzedAsset(asset, retimedID: retimedID)
            self.transitions = transitions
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
            voiceReplacementFailure?.errorDescription ?? taps.values.lazy.compactMap(\.issue).first
        }

        /// Applies `edits` and the shots' volumes in place. Returns false when the edits need a new DSP stage or
        /// retimed normalization requires a fresh analysis. When only a volume changed, the normalization gain stays
        /// until the caller has measured again.
        @discardableResult
        package func update(edits: AudioEdits, levels: ShotLevels, analysis: LoudnessAnalysis? = nil) -> Bool {
            guard accommodates(edits) else { return false }
            let matching = asset.reference.flatMap { reference in
                analysis.flatMap {
                    $0.matchesPlayback(reference, edits: edits, retimedID: asset.retimedID, transitions: transitions,
                                       levels: levels) ? $0 : nil
                }
            }
            let normalizes = edits.normalizeLoudness && !edits.silencesTrack
            let holdsGain = normalized.withLock { $0 == edits.loudnessSource }
            if asset.retimedID != nil, normalizes, matching == nil, !holdsGain { return false }
            normalized.withLock {
                if !normalizes { $0 = nil } else if matching != nil { $0 = edits.loudnessSource }
            }
            // The limiter first, so a raised shot never plays without it. Turned off, it stays on for a moment.
            for (trackID, tap) in taps {
                let normalizedGain: Double? = normalizes ? matching?.gains[trackID] : 1.0
                tap.update(edits: edits, gain: normalizedGain, hasLevels: levels.isActive)
            }
            liveLevels.update(levels)
            return true
        }

        /// Plays without Normalise Loudness when measuring failed, so no gain from before the change stays.
        package func updateWithoutLoudness(edits: AudioEdits, levels: ShotLevels) {
            var edits = edits
            edits.normalizeLoudness = false
            update(edits: edits, levels: levels)
        }

        /// Returns the peak/RMS/limiting snapshot accumulated since the previous poll.
        public func pollMeter() -> AudioMeterReading? {
            primaryTap?.pollMeter()
        }

        var primaryTap: AudioPlayerTap? {
            if let primaryTrackID, let tap = taps[primaryTrackID] { return tap }
            return taps.values.first
        }
    }

    package struct BoundaryFade: Equatable, @unchecked Sendable {
        package let timeRange: CMTimeRange
        package let isFadeIn: Bool

        package init(timeRange: CMTimeRange, isFadeIn: Bool) {
            self.timeRange = timeRange
            self.isFadeIn = isFadeIn
        }
    }

    /// An overlapping equal-power crossfade centred on a join (or J/L-shifted audio split point)
    /// between two non-contiguous source ranges. The composition track carries the outgoing audio
    /// before `join` and the incoming audio after it; the handles supply the other side of the overlap
    /// and any J-Cut lead-in or L-Cut trail-out span.
    struct BoundaryCrossfade: Equatable, @unchecked Sendable {
        let join: CMTime
        /// Frames on each side of the audio crossfade centre at the plan's sample rate.
        let halfFrames: Int
        /// Audio split offset in frames relative to `join` (`< 0` = J-Cut, `> 0` = L-Cut).
        let offsetFrames: Int
        /// Interleaved incoming source audio for the `incomingHandleFrames` before `join`.
        let incoming: [Float]
        /// Interleaved outgoing source audio for the `outgoingHandleFrames` after `join`.
        let outgoing: [Float]

        init(join: CMTime, halfFrames: Int, offsetFrames: Int = 0, incoming: [Float], outgoing: [Float]) {
            self.join = join
            self.halfFrames = halfFrames
            self.offsetFrames = offsetFrames
            self.incoming = incoming
            self.outgoing = outgoing
        }

        var incomingHandleFrames: Int { max(0, halfFrames - offsetFrames) }
        var outgoingHandleFrames: Int { max(0, halfFrames + offsetFrames) }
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
        /// Each shot's volume, applied with the fades.
        var levels = ShotLevels.none

        static let empty = BoundaryPlan()

        var hasFades: Bool { !fades.isEmpty || !crossfades.isEmpty || !fallbackFades.isEmpty }
        var isEmpty: Bool { !hasFades && !levels.isActive }
    }

    // The weak asset is assigned at initialization and is only read for identity comparisons.
    fileprivate final class AnalyzedAsset: @unchecked Sendable {
        private(set) weak var reference: AVAsset?
        let retimedID: UUID?

        init(_ asset: AVAsset, retimedID: UUID? = nil) {
            reference = asset
            self.retimedID = retimedID
        }
    }

    /// Build a persistent playback mix + live session once per `AVPlayerItem` so slider changes
    /// update parameters smoothly in-place and meters reflect the processed output.
    /// Each tap renders its track ahead of the player on its own reader. `waitsForRenderer` is for
    /// readers that drive the mix faster than real time; a player never waits.
    package static func playbackSession(for asset: AVAsset, edits: AudioEdits, levels: ShotLevels,
                                       analysis: LoudnessAnalysis? = nil,
                                       waitsForRenderer: Bool = false,
                                       transitions: [ResolvedTransitionSpan] = []) async throws -> (mix: AVAudioMix, session: PlaybackSession)? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let previewReplacements: (sources: [VoiceReplacementMixer.LoadedSource], failures: [VoiceReplacementError]) =
            (!edits.voiceReplacements.isEmpty && !edits.silencesTrack)
            ? await VoiceReplacementMixer.loadForPreview(edits.voiceReplacements)
            : ([], [])
        let replacementSources = previewReplacements.sources
        let primary = try await primaryTrack(in: asset)
        let duration = try await asset.load(.duration)
        let matching = analysis.flatMap {
            $0.matches(asset, edits: edits, transitions: transitions, levels: levels) ? $0 : nil
        }
        let liveLevels = LiveShotLevels(levels)
        var parameters: [AVAudioMixInputParameters] = []
        var taps: [CMPersistentTrackID: AudioPlayerTap] = [:]
        for track in tracks {
            let description = try await track.load(.formatDescriptions).first
            let boundaries = try await boundaryPlan(for: track, transitions: transitions, levels: levels)
            let normalizedGain = try await gain(for: track, asset: asset, edits: edits, analysis: matching,
                                                boundaries: boundaries, voiceReplacements: replacementSources)
            let params = AVMutableAudioMixInputParameters(track: track)
            let (tap, client) = try AudioPlayerTap.makeWithClient(
                edits: edits, gain: normalizedGain, boundaries: boundaries,
                channelLabels: channelLabels(for: description), channels: channelCount(of: description),
                meterOutput: true, stages: stages(for: edits, description: description, engines: .automatic),
                previewSource: .track(track, of: asset, duration: duration, description: description,
                                      boundaries: boundaries, liveLevels: liveLevels,
                                      voiceReplacements: replacementSources),
                waitsForRenderer: waitsForRenderer, liveLevels: liveLevels
            )
            params.audioTapProcessor = tap
            parameters.append(params)
            taps[track.trackID] = client
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        let session = PlaybackSession(asset: asset, taps: taps, primaryTrackID: primary?.trackID, transitions: transitions,
                                      liveLevels: liveLevels, edits: edits,
                                      voiceReplacementFailure: previewReplacements.failures.first)
        return (mix, session)
    }

    private static func playbackSession(for carrier: AVAsset, retimed: RetimedPlayback, edits: AudioEdits, levels: ShotLevels,
                                        analysis: LoudnessAnalysis?, measuredGain: Double?, waitsForRenderer: Bool, startingAt: CMTime)
        async throws -> (mix: AVAudioMix, session: PlaybackSession)? {
        // A Composite level over 100% comes on top of the clip's own gain, so the sum can be above the clip's limit.
        var checked = edits
        checked.gainDB = min(checked.gainDB, AudioEdits.gainRange.upperBound)
        guard checked.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await carrier.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let previewReplacements: (sources: [VoiceReplacementMixer.LoadedSource], failures: [VoiceReplacementError]) =
            (!edits.voiceReplacements.isEmpty && !edits.silencesTrack)
            ? await VoiceReplacementMixer.loadForPreview(edits.voiceReplacements)
            : ([], [])
        let replacementSources = previewReplacements.sources
        let primary = try await primaryTrack(in: carrier)
        let matching = analysis.flatMap { $0.matchesPlayback(carrier, edits: edits, retimedID: retimed.id, transitions: [], levels: levels) ? $0 : nil }
        let liveLevels = LiveShotLevels(levels)
        var parameters: [AVAudioMixInputParameters] = []
        var taps: [CMPersistentTrackID: AudioPlayerTap] = [:]
        for track in tracks {
            let params = AVMutableAudioMixInputParameters(track: track)
            let processing: (tap: MTAudioProcessingTap, client: AudioPlayerTap)
            do {
                let original = try await retimed.track(for: track.trackID, levels: levels)
                let normalizedGain: Double
                if edits.normalizeLoudness, !edits.silencesTrack {
                    if let measuredGain {
                        normalizedGain = measuredGain
                    } else if let gain = matching?.gain(for: track.trackID, edits: edits, delivery: original.delivery) {
                        normalizedGain = gain
                    } else {
                        normalizedGain = try await gain(for: original.input, edits: edits, delivery: original.delivery,
                                                        voiceReplacements: replacementSources)
                    }
                } else {
                    normalizedGain = 1
                }
                processing = try AudioPlayerTap.makeWithClient(
                    edits: edits, gain: normalizedGain, boundaries: BoundaryPlan(levels: levels),
                    channelLabels: channelLabels(for: original.description), channels: original.delivery.sourceChannels,
                    meterOutput: true, stages: stages(for: edits, description: original.description, engines: .automatic),
                    previewSource: .retimed(original.input, delivery: original.delivery, startingAt: startingAt,
                                            liveLevels: liveLevels, voiceReplacements: replacementSources),
                    waitsForRenderer: waitsForRenderer, liveLevels: liveLevels)
            } catch {
                try Task.checkCancellation()
                processing = try AudioPlayerTap.makeWithClient(
                    edits: edits, gain: 1, boundaries: .empty, channelLabels: nil, channels: nil,
                    meterOutput: false, stages: nil, previewSource: .silentCarrier(reason: error))
            }
            params.audioTapProcessor = processing.tap
            parameters.append(params)
            taps[track.trackID] = processing.client
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        let session = PlaybackSession(asset: carrier, taps: taps, primaryTrackID: primary?.trackID, retimedID: retimed.id,
                                      liveLevels: liveLevels, edits: edits,
                                      voiceReplacementFailure: previewReplacements.failures.first)
        return (mix, session)
    }

    private static func measurePlaybackLoudness(for carrier: AVAsset, retimed: RetimedPlayback,
                                                edits: AudioEdits, levels: ShotLevels) async throws -> LoudnessAnalysis? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let tracks = try await carrier.loadTracks(withMediaType: .audio)
        let replacementSources = edits.voiceReplacements.isEmpty
            ? []
            : try await VoiceReplacementMixer.load(edits.voiceReplacements)
        let primary = try await primaryTrack(in: carrier)
        var gains: [CMPersistentTrackID: Double] = [:]
        var lufs: [CMPersistentTrackID: Double] = [:]
        var formats: [CMPersistentTrackID: AudioDeliveryFormat.Key] = [:]
        for track in tracks where retimed.tracks[track.trackID] != nil {
            let original = try await retimed.track(for: track.trackID, levels: levels)
            let measured = try await measureTrack(.retimed(original.input), edits: edits, delivery: original.delivery,
                                                  channelLabels: channelLabels(for: original.description),
                                                  engines: .automatic, tapes: AudioStageTapes(),
                                                  voiceReplacements: replacementSources)
            gains[track.trackID] = measured.gain
            lufs[track.trackID] = measured.integratedLUFS
            formats[track.trackID] = original.delivery.key
        }
        guard !gains.isEmpty else { return nil }
        return LoudnessAnalysis(asset: AnalyzedAsset(carrier, retimedID: retimed.id), source: edits.loudnessSource, levels: levels,
                                gains: gains, loudnessLUFS: lufs, formats: formats, isPreview: true,
                                primaryTrackID: primary?.trackID, ceilingDB: AudioTruePeak.defaultCeilingDB)
    }

    /// Prepare an updated mix without replacing the player item or changing its playhead.
    package static func playbackMix(for asset: AVAsset, edits: AudioEdits,
                                   analysis: LoudnessAnalysis? = nil,
                                   transitions: [ResolvedTransitionSpan] = [],
                                   levels: ShotLevels = .none) async throws -> AVAudioMix? {
        try await playbackMix(for: asset, edits: edits, analysis: analysis, engines: .automatic,
                              transitions: transitions, levels: levels)
    }

    static func playbackMix(for asset: AVAsset, edits: AudioEdits, analysis: LoudnessAnalysis?,
                            engines: AudioProcessor.Engines,
                            transitions: [ResolvedTransitionSpan] = [],
                            levels: ShotLevels = .none) async throws -> AVAudioMix? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let needsFades = tracks.contains { hasBoundaryFades(for: $0) }
        guard !edits.isNeutral || needsFades || levels.isActive else { return nil }
        var parameters: [AVAudioMixInputParameters] = []
        let matching = analysis.flatMap {
            $0.matches(asset, edits: edits, transitions: transitions, levels: levels) ? $0 : nil
        }
        let replacementSources = (!edits.voiceReplacements.isEmpty && !edits.silencesTrack)
            ? try await VoiceReplacementMixer.load(edits.voiceReplacements)
            : []
        let duration = try await asset.load(.duration)
        for track in tracks {
            let boundaries = try await boundaryPlan(for: track, transitions: transitions, levels: levels)
            let gain = try await gain(for: track, asset: asset, edits: edits, analysis: matching,
                                      engines: engines, boundaries: boundaries, voiceReplacements: replacementSources)
            let input = AVMutableAudioMixInputParameters(track: track)
            if edits.silencesTrack {
                input.setVolume(0, at: .zero)
            } else {
                let description = try await track.load(.formatDescriptions).first
                // This mix is read by asset readers, which run faster than real time.
                input.audioTapProcessor = try AudioPlayerTap.makeWithClient(
                    edits: edits, gain: gain, boundaries: boundaries,
                    channelLabels: channelLabels(for: description), channels: channelCount(of: description),
                    meterOutput: false, stages: stages(for: edits, description: description, engines: engines),
                    previewSource: .track(track, of: asset, duration: duration, description: description,
                                          boundaries: boundaries, voiceReplacements: replacementSources),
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
    /// `liveLevels` replaces the plan's shot volumes, and can change while the mix is read.
    static func boundaryMix(for track: AVAssetTrack, plan: BoundaryPlan, liveLevels: LiveShotLevels? = nil)
        throws -> (mix: AVAudioMix, monitor: BoundaryTapMonitor)? {
        guard !plan.isEmpty else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        let (tap, client) = try AudioPlayerTap.makeWithClient(
            edits: AudioEdits(), gain: 1, boundaries: plan, channelLabels: nil, channels: nil,
            meterOutput: false, stages: nil, processes: false, liveLevels: liveLevels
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
    package static func measureLoudness(for asset: AVAsset, edits: AudioEdits,
                                       transitions: [ResolvedTransitionSpan] = [],
                                       levels: ShotLevels = .none) async throws -> LoudnessAnalysis? {
        try await measureLoudness(for: asset, edits: edits, ceilingDB: AudioTruePeak.defaultCeilingDB, engines: .automatic,
                                  transitions: transitions, levels: levels)
    }

    /// Preview analysis with another ceiling.
    static func measureLoudness(for asset: AVAsset, edits: AudioEdits, ceilingDB: Double,
                                engines: AudioProcessor.Engines,
                                transitions: [ResolvedTransitionSpan] = [],
                                levels: ShotLevels = .none) async throws -> LoudnessAnalysis? {
        try await measureLoudness(for: asset, edits: edits, deliveries: nil, ceilingDB: ceilingDB, engines: engines,
                                  transitions: transitions, levels: levels)
    }

    /// Measures each track in the format its export delivers. Tracks missing from `deliveries`
    /// use their preview format.
    static func measureLoudness(for asset: AVAsset, edits: AudioEdits,
                                deliveries: [CMPersistentTrackID: AudioDeliveryFormat]?,
                                ceilingDB: Double = AudioTruePeak.defaultCeilingDB,
                                engines: AudioProcessor.Engines = .automatic,
                                boundaryPlans: [CMPersistentTrackID: BoundaryPlan] = [:],
                                transitions: [ResolvedTransitionSpan] = [],
                                levels: ShotLevels,
                                tracks: [AVAssetTrack]? = nil,
                                tapes: AudioStageTapes? = nil,
                                recordProgress: @escaping @Sendable () -> Void = {}) async throws -> LoudnessAnalysis? {
        guard edits.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let tracks = if let tracks { tracks } else { try await asset.loadTracks(withMediaType: .audio) }
        let primary = try await primaryTrack(in: asset)
        var gains: [CMPersistentTrackID: Double] = [:]
        var lufs: [CMPersistentTrackID: Double] = [:]
        var formats: [CMPersistentTrackID: AudioDeliveryFormat.Key] = [:]
        var primaryCeiling = ceilingDB
        // Every pass owns its reader and chain, so tracks are independent. Two at a time bounds the decoders.
        struct Measured: Sendable {
            let trackID: CMPersistentTrackID
            let delivery: AudioDeliveryFormat
            let gain: Double
            let integratedLUFS: Double?
        }
        let replacementSources = edits.voiceReplacements.isEmpty
            ? []
            : try await VoiceReplacementMixer.load(edits.voiceReplacements)
        let media = UncheckedBox((asset: asset, tracks: tracks, replacements: replacementSources))
        let trackCount = tracks.count
        let nextTrack = OSAllocatedUnfairLock(initialState: 0)
        let tapes = tapes ?? AudioStageTapes()
        try await withOrderedAnalysis(limit: 2, read: {
            nextTrack.withLock { next -> Int? in
                guard next < trackCount else { return nil }
                defer { next += 1 }
                return next
            }
        }, analyse: { (index: Int) async throws -> Measured? in
            let asset = media.value.asset
            let track = media.value.tracks[index]
            guard let delivery = try await delivery(for: track, in: deliveries, ceilingDB: ceilingDB) else { return nil }
            let plan = if let cached = boundaryPlans[track.trackID] { cached }
                else { try await boundaryPlan(for: track, transitions: transitions, levels: levels, recordProgress: recordProgress) }
            let labels = channelLabels(for: try await track.load(.formatDescriptions).first)
            let duration = try await asset.load(.duration)
            let input = LoudnessInput.track(asset: asset, track: track, duration: duration, boundaries: plan)
            let measured = try await measureTrack(input, edits: edits, delivery: delivery,
                                                  channelLabels: labels, engines: engines, tapes: tapes,
                                                  voiceReplacements: media.value.replacements,
                                                  recordProgress: recordProgress)
            return Measured(trackID: track.trackID, delivery: delivery, gain: measured.gain,
                            integratedLUFS: measured.integratedLUFS)
        }, consume: { measured in
            guard let measured else { return true }
            gains[measured.trackID] = measured.gain
            formats[measured.trackID] = measured.delivery.key
            if let integrated = measured.integratedLUFS { lufs[measured.trackID] = integrated }
            if measured.trackID == primary?.trackID { primaryCeiling = measured.delivery.ceilingDB }
            return true
        })
        return LoudnessAnalysis(asset: AnalyzedAsset(asset), source: edits.loudnessSource, transitions: transitions,
                                levels: levels, gains: gains,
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
        guard timeline.hasRetimeEdits else {
            return try await waveform(for: timeline.asset(from: sourceURL), bins: bins)
        }
        let asset = try await MediaFormats.prepareVideoAsset(sourceURL, preciseTiming: true)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration)
        let segments = try await timeline.snappedSegments(sourceDuration: duration, track: video)
        return try await waveform(original: asset, segments: segments,
                                  transitions: timeline.resolvedTransitions(segments: segments, sourceDuration: duration),
                                  bins: bins)
    }

    package static func waveform(for source: PlaybackSource, bins: Int = 256) async throws -> StereoWaveform? {
        if let retimed = source.retimed {
            return try await waveform(original: retimed.original, segments: retimed.segments,
                                      transitions: retimed.transitions, bins: bins)
        }
        return try await waveform(for: source.asset, bins: bins)
    }

    private static func waveform(original asset: AVAsset, segments: [TimelineSegment],
                                 transitions: [ResolvedTransitionSpan], bins: Int) async throws -> StereoWaveform? {
        guard let track = try await primaryTrack(in: asset),
              let format = try await delivery(for: track, in: nil, ceilingDB: AudioTruePeak.defaultCeilingDB) else { return nil }
        let range = try await track.load(.timeRange)
        let input = try RetimedAudioExportInput(asset: asset, track: track, segments: segments,
                                                trackRange: range, sampleRate: format.sampleRate,
                                                transitions: transitions, levels: ShotLevels.none)
        return try await retimedWaveform(input, delivery: format, count: max(1, min(4_096, bins)),
                                        on: MediaReaderQueue("audio.retimed-waveform"))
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
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: floatPCM)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not decode this audio track.") }
        reader.add(output)
        return try waveform(samples: AssetReaderAudioSource(reader: reader, output: output), duration: duration,
                            count: count, channelCount: channelCount)
    }

    private static func retimedWaveform(_ input: RetimedAudioExportInput, delivery: AudioDeliveryFormat,
                                        count: Int, on queue: isolated MediaReaderQueue) throws -> StereoWaveform? {
        guard input.plan.totalFrames > 0 else { return nil }
        return try waveform(samples: input.makeSource(delivery: delivery), duration: input.duration.seconds,
                            count: count, channelCount: delivery.sourceChannels)
    }

    private static func waveform(samples: AudioSampleSource, duration: Double,
                                 count: Int, channelCount: Int) throws -> StereoWaveform {
        var left = [Float](repeating: 0, count: count)
        var right = left
        try read(samples) { sample, buffers, format in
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

    package static func channelCount(for source: PlaybackSource) async throws -> Int {
        try await channelCount(for: source.retimed?.original ?? source.asset)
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
    package static func boundaryFades(for track: AVAssetTrack) -> [BoundaryFade] {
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

    /// A join between adjacent composition segments that can take an overlapping crossfade
    /// and/or J/L audio split offset.
    struct BoundaryJoin: Equatable, @unchecked Sendable {
        let join: CMTime
        let halfSeconds: Double
        let splitOffsetSeconds: Double
        let outgoingURL: URL
        let outgoingTrackID: CMPersistentTrackID
        /// Source time just after the outgoing segment ends.
        let outgoingSourceEnd: CMTime
        let incomingURL: URL
        let incomingTrackID: CMPersistentTrackID
        /// Source time where the incoming segment starts.
        let incomingSourceStart: CMTime

        init(join: CMTime, halfSeconds: Double, splitOffsetSeconds: Double = 0,
             outgoingURL: URL, outgoingTrackID: CMPersistentTrackID, outgoingSourceEnd: CMTime,
             incomingURL: URL, incomingTrackID: CMPersistentTrackID, incomingSourceStart: CMTime) {
            self.join = join
            self.halfSeconds = halfSeconds
            self.splitOffsetSeconds = splitOffsetSeconds
            self.outgoingURL = outgoingURL
            self.outgoingTrackID = outgoingTrackID
            self.outgoingSourceEnd = outgoingSourceEnd
            self.incomingURL = incomingURL
            self.incomingTrackID = incomingTrackID
            self.incomingSourceStart = incomingSourceStart
        }
    }

    /// Computes clamped crossfade half-duration (up to 1.0 s, i.e. 2.0 s full equal-power crossfade)
    /// and J/L split offset for one audio join against adjacent segment lengths.
    static func resolvedAudioJoinParameters(
        for transition: ResolvedTransitionSpan?,
        outgoingDuration: Double,
        incomingDuration: Double,
        hasAdjacentLeft: Bool = false,
        hasAdjacentRight: Bool = false
    ) -> (halfSeconds: Double, splitOffsetSeconds: Double) {
        let safeOut = outgoingDuration.isFinite && outgoingDuration > 0 ? outgoingDuration : 0
        let safeIn = incomingDuration.isFinite && incomingDuration > 0 ? incomingDuration : 0
        guard let transition else {
            let half = max(0.0, min(crossfadeHalfSeconds, safeOut * 0.45, safeIn * 0.45))
            return (half, 0.0)
        }
        let maxHalfLimit = TimelineTransition.maxEffectiveAudioCrossfade * 0.5
        let requestedHalf: Double
        if transition.effectiveAudioCrossfade > 1e-6 {
            requestedHalf = min(maxHalfLimit, transition.effectiveAudioCrossfade * 0.5)
        } else {
            // Fall back to the 20 ms de-click crossfade when a transition has zero audio crossfade
            // (e.g. an audio-only J/L cut or explicit 0 s crossfade).
            requestedHalf = crossfadeHalfSeconds
        }
        let outBudget = hasAdjacentLeft ? safeOut * 0.45 : max(0.0, safeOut - boundaryFadeSeconds)
        let inBudget = hasAdjacentRight ? safeIn * 0.45 : max(0.0, safeIn - boundaryFadeSeconds)

        let rawSplit = transition.effectiveAudioSplitOffset
        let split: Double
        if rawSplit < 0 {
            split = -min(-rawSplit, outBudget)
        } else if rawSplit > 0 {
            split = min(rawSplit, inBudget)
        } else {
            split = 0
        }
        let maxHalf = max(0.0, min(outBudget + split, inBudget - split))
        let half = min(requestedHalf, maxHalf)
        return (half == 0 ? 0 : half, split == 0 ? 0 : split)
    }

    /// Joins where two non-empty segments meet with a source discontinuity. Contiguous splits are
    /// left out: they play straight through, with no fade or crossfade.
    static func boundaryJoins(for track: AVAssetTrack,
                              transitions: [ResolvedTransitionSpan] = []) -> (crossfade: [BoundaryJoin], contiguous: [CMTime]) {
        guard let track = track as? AVCompositionTrack else { return ([], []) }
        let segments = track.segments.filter { $0.timeMapping.target.duration > .zero }
        var joins: [BoundaryJoin] = []
        var contiguous: [CMTime] = []

        func isDiscontinuousJoin(at pairIndex: Int) -> Bool {
            guard pairIndex >= 0, pairIndex + 1 < segments.count else { return false }
            let out = segments[pairIndex]
            let inc = segments[pairIndex + 1]
            guard !out.isEmpty, !inc.isEmpty,
                  let outURL = out.sourceURL, let incURL = inc.sourceURL,
                  abs((inc.timeMapping.target.start - out.timeMapping.target.end).seconds) < 1e-6 else {
                return false
            }
            if outURL == incURL, out.sourceTrackID == inc.sourceTrackID,
               abs((inc.timeMapping.source.start - out.timeMapping.source.end).seconds) < 1e-6 {
                return false
            }
            return true
        }

        for pairIndex in 0..<max(0, segments.count - 1) {
            let outgoing = segments[pairIndex]
            let incoming = segments[pairIndex + 1]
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
            let matchingTransition = transitions
                .filter { abs($0.joinEditedTime - next.start.seconds) < 0.02 }
                .min { abs($0.joinEditedTime - next.start.seconds) < abs($1.joinEditedTime - next.start.seconds) }
            let hasLeft = isDiscontinuousJoin(at: pairIndex - 1)
            let hasRight = isDiscontinuousJoin(at: pairIndex + 1)
            let (half, splitOffset) = resolvedAudioJoinParameters(
                for: matchingTransition,
                outgoingDuration: target.duration.seconds,
                incomingDuration: next.duration.seconds,
                hasAdjacentLeft: hasLeft,
                hasAdjacentRight: hasRight
            )
            guard half > 0 || abs(splitOffset) > 1e-6 else { continue }
            joins.append(BoundaryJoin(join: next.start, halfSeconds: half, splitOffsetSeconds: splitOffset,
                                      outgoingURL: outgoingURL, outgoingTrackID: outgoing.sourceTrackID,
                                      outgoingSourceEnd: sourceEnd,
                                      incomingURL: incomingURL, incomingTrackID: incoming.sourceTrackID,
                                      incomingSourceStart: sourceStart))
        }
        return (joins, contiguous)
    }

    /// Fades for gap edges and the timeline's ends, and overlapping crossfades at ripple joins whose
    /// source has audio on both sides of the cut. Joins without handles keep the dip fades. The arguments have no
    /// defaults, so that no caller can leave out part of what is heard.
    static func boundaryPlan(for track: AVAssetTrack, transitions: [ResolvedTransitionSpan],
                             levels: ShotLevels,
                             recordProgress: @escaping @Sendable () -> Void = {}) async throws -> BoundaryPlan {
        let fades = boundaryFades(for: track)
        guard !fades.isEmpty else { return BoundaryPlan(levels: levels) }
        let (joins, contiguous) = boundaryJoins(for: track, transitions: transitions)
        let atContiguousJoin: (BoundaryFade) -> Bool = { fade in
            contiguous.contains { time in
                fade.isFadeIn ? fade.timeRange.start == time : fade.timeRange.end == time
            }
        }
        var plan = BoundaryPlan(levels: levels)
        plan.fallbackFades = fades.filter { !atContiguousJoin($0) }
        plan.fades = plan.fallbackFades
        guard !joins.isEmpty else { return plan }
        var sources: [HandleSource] = []
        func source(_ url: URL, _ id: CMPersistentTrackID) async throws -> Int? {
            if let index = sources.firstIndex(where: { $0.url == url && $0.trackID == id }) { return index }
            let asset = AVURLAsset(url: url.mediaFile)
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
                                                    channels: format.channels, recordProgress: recordProgress,
                                                    on: MediaReaderQueue("audio.crossfade"))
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
                                         channels: Int, recordProgress: @Sendable () -> Void = {},
                                         on queue: isolated MediaReaderQueue) throws -> [BoundaryCrossfade] {
        var result: [BoundaryCrossfade] = []
        for request in requests {
            try Task.checkCancellation()
            recordProgress()
            let join = request.join
            let requestedHalf = max(0, Int((join.halfSeconds * sampleRate).rounded(.down)))
            let requestedOffset = Int((join.splitOffsetSeconds * sampleRate).rounded())
            guard let incomingStart = AudioExportRenderer.frameIndex(of: join.incomingSourceStart, rate: sampleRate),
                  let outgoingEnd = AudioExportRenderer.frameIndex(of: join.outgoingSourceEnd, rate: sampleRate)
            else { continue }

            let incomingSource = sources[request.incoming]
            let outgoingSource = sources[request.outgoing]
            let incomingTrackStart = AudioExportRenderer.frameIndex(of: incomingSource.timeRange.start, rate: sampleRate) ?? 0
            let outgoingTrackEnd = AudioExportRenderer.frameIndex(of: outgoingSource.timeRange.end, rate: sampleRate) ?? outgoingEnd
            let availableIncoming = max(Int64(0), incomingStart - incomingTrackStart)
            let availableOutgoing = max(Int64(0), outgoingTrackEnd - outgoingEnd)

            // Clamp J/L split offset and crossfade half-width to the actually available source audio handles.
            let clampedOffset: Int
            if requestedOffset < 0 {
                clampedOffset = -min(-requestedOffset, Int(min(Int64(Int.max), availableIncoming)))
            } else if requestedOffset > 0 {
                clampedOffset = min(requestedOffset, Int(min(Int64(Int.max), availableOutgoing)))
            } else {
                clampedOffset = 0
            }
            let maxHalfIn = max(Int64(0), availableIncoming + Int64(clampedOffset))
            let maxHalfOut = max(Int64(0), availableOutgoing - Int64(clampedOffset))
            let half = min(requestedHalf, Int(min(Int64(Int.max), min(maxHalfIn, maxHalfOut))))
            guard half > 0 || clampedOffset != 0 else { continue }

            let incomingFrames = max(0, half - clampedOffset)
            let outgoingFrames = max(0, half + clampedOffset)

            // Handles sit on the same frame grid the composition renders: the incoming handle ends
            // on the frame before the incoming segment's first, the outgoing one starts on the frame
            // after the outgoing segment's last.
            let incoming: [Float]
            if incomingFrames > 0 {
                guard let decoded = try decodeHandle(incomingSource, firstFrame: incomingStart - Int64(incomingFrames),
                                                     frames: incomingFrames, sampleRate: sampleRate, channels: channels,
                                                     recordProgress: recordProgress)
                else { continue }
                incoming = decoded
            } else {
                incoming = []
            }
            let outgoing: [Float]
            if outgoingFrames > 0 {
                guard let decoded = try decodeHandle(outgoingSource, firstFrame: outgoingEnd,
                                                     frames: outgoingFrames, sampleRate: sampleRate, channels: channels,
                                                     recordProgress: recordProgress)
                else { continue }
                outgoing = decoded
            } else {
                outgoing = []
            }
            result.append(BoundaryCrossfade(join: join.join, halfFrames: half, offsetFrames: clampedOffset,
                                            incoming: incoming, outgoing: outgoing))
        }
        return result.sorted { $0.join < $1.join }
    }

    package static func time(ofFrame frame: Int64, rate: Double) -> CMTime {
        let scale = CMTimeScale(rate.rounded())
        return Double(scale) == rate ? CMTime(value: frame, timescale: scale)
            : CMTime(seconds: Double(frame) / rate, preferredTimescale: 1_000_000_000)
    }

    /// Decodes exactly `frames` of interleaved Float PCM starting at source frame `firstFrame`,
    /// or nil when the source has no audio there or its format differs from the plan.
    private static func decodeHandle(_ source: HandleSource, firstFrame: Int64, frames: Int,
                                     sampleRate: Double, channels: Int,
                                     recordProgress: @Sendable () -> Void = {}) throws -> [Float]? {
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
            recordProgress()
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
    package static func applyBoundaryFades(_ fades: [BoundaryFade], to buffers: UnsafeMutableAudioBufferListPointer,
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

    /// Applies `plan` to a rendered slice: each shot's volume, then crossfades when the slice matches the handles'
    /// format, otherwise the dip fades at every boundary. `levels` are the plan's volumes on this slice's rate.
    static func applyBoundaries(_ plan: BoundaryPlan, levels: ShotLevelGain, to buffers: UnsafeMutableAudioBufferListPointer,
                                frames: Int, start: CMTime, rate: Double) {
        guard frames > 0, start.isNumeric, rate > 0 else { return }
        if levels.isActive, let first = AudioExportRenderer.frameIndex(of: start, rate: rate) {
            levels.apply(to: buffers, frames: frames, start: first)
        }
        guard plan.hasFades else { return }
        let channels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard !plan.crossfades.isEmpty, rate == plan.sampleRate, channels == plan.channels else {
            applyBoundaryFades(plan.fallbackFades, to: buffers, frames: frames, start: start, rate: rate)
            return
        }
        applyBoundaryFades(plan.fades, to: buffers, frames: frames, start: start, rate: rate)
        applyCrossfades(plan.crossfades, levels: levels, channels: channels, to: buffers, frames: frames, start: start, rate: rate)
    }

    /// Equal-power overlap and optional J/L split: before `join` the composition holds the outgoing
    /// audio and `incoming` supplies the incoming head handle; after `join` the composition holds the
    /// incoming audio and `outgoing` supplies the outgoing tail handle.
    /// Joins and slices are placed on whole frames, so every slice of one stream agrees on each
    /// join's position. `crossfades` is ordered by join; only joins overlapping the slice are visited.
    /// Each handle has the volume of the shot it came from.
    static func applyCrossfades(_ crossfades: [BoundaryCrossfade], levels: ShotLevelGain, channels: Int,
                                to buffers: UnsafeMutableAudioBufferListPointer,
                                frames: Int, start: CMTime, rate: Double) {
        guard let sliceStart = AudioExportRenderer.frameIndex(of: start, rate: rate) else { return }
        func joinFrame(_ crossfade: BoundaryCrossfade) -> Int64 {
            AudioExportRenderer.frameIndex(of: crossfade.join, rate: rate) ?? 0
        }
        func spanEndFrame(_ crossfade: BoundaryCrossfade) -> Int64 {
            joinFrame(crossfade) + Int64(crossfade.outgoingHandleFrames)
        }
        var lower = 0
        var upper = crossfades.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if spanEndFrame(crossfades[mid]) <= sliceStart { lower = mid + 1 } else { upper = mid }
        }
        let sliceEnd = sliceStart + Int64(frames)
        for crossfade in crossfades[lower...] {
            let half = crossfade.halfFrames
            let offset = crossfade.offsetFrames
            let absoluteJoin = joinFrame(crossfade)
            let incomingFrames = crossfade.incomingHandleFrames
            let outgoingFrames = crossfade.outgoingHandleFrames
            let spanStart = absoluteJoin - Int64(incomingFrames)
            let spanEnd = absoluteJoin + Int64(outgoingFrames)
            if spanStart >= sliceEnd { break }
            if spanEnd <= sliceStart { continue }

            let first = max(0, Int(spanStart - sliceStart))
            let last = min(frames, Int(spanEnd - sliceStart))
            guard first < last else { continue }

            let audioJoin = absoluteJoin + Int64(offset)
            let fadeStart = audioJoin - Int64(half)
            let fadeEnd = audioJoin + Int64(half)
            let fadeLength = Double(2 * half)

            let hasLevels = levels.isActive
            var channelBase = 0
            for buffer in buffers {
                let stride = Int(buffer.mNumberChannels)
                defer { channelBase += stride }
                guard stride > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let available = min(last, Int(buffer.mDataByteSize) / (stride * MemoryLayout<Float>.size))
                guard first < available else { continue }
                for frame in first..<available {
                    let absFrame = sliceStart + Int64(frame)
                    let outgoingGain: Float
                    let incomingGain: Float
                    if absFrame < fadeStart {
                        outgoingGain = 1
                        incomingGain = 0
                    } else if absFrame >= fadeEnd {
                        outgoingGain = 0
                        incomingGain = 1
                    } else if half > 0 {
                        let progress = (Double(absFrame - fadeStart) + 0.5) / fadeLength
                        outgoingGain = Float(cos(progress * .pi / 2))
                        incomingGain = Float(sin(progress * .pi / 2))
                    } else {
                        outgoingGain = 0
                        incomingGain = 1
                    }
                    let sides = hasLevels ? levels.gains(aroundJoin: absoluteJoin, at: absFrame) : (before: 1, after: 1)
                    for lane in 0..<stride {
                        let channel = channelBase + lane
                        guard channel < channels else { continue }
                        let main = data[frame * stride + lane]
                        if absFrame < absoluteJoin {
                            let handleIndex = Int(absFrame - spanStart)
                            let sampleIndex = handleIndex * channels + channel
                            if sampleIndex < crossfade.incoming.count {
                                let other = crossfade.incoming[sampleIndex]
                                data[frame * stride + lane] = main * outgoingGain + other * sides.after * incomingGain
                            }
                        } else {
                            let handleIndex = Int(absFrame - absoluteJoin)
                            let sampleIndex = handleIndex * channels + channel
                            if sampleIndex < crossfade.outgoing.count {
                                let other = crossfade.outgoing[sampleIndex]
                                data[frame * stride + lane] = main * incomingGain + other * sides.before * outgoingGain
                            }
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

    package static let floatPCM: [String: Int] = [
        AVFormatIDKey: Int(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: 1, AVLinearPCMIsBigEndianKey: 0, AVLinearPCMIsNonInterleaved: 0,
    ]



    /// The normalization gain for `track`: from `analysis` when it was measured for this delivery,
    /// otherwise measured now. Without a delivery the track's preview format is used.
    static func gain(for track: AVAssetTrack, asset: AVAsset, edits: AudioEdits, analysis: LoudnessAnalysis?,
                     delivery: AudioDeliveryFormat? = nil,
                     engines: AudioProcessor.Engines = .automatic, boundaries: BoundaryPlan,
                     tapes: AudioStageTapes? = nil,
                     voiceReplacements: [VoiceReplacementMixer.LoadedSource]? = nil,
                     recordProgress: @escaping @Sendable () -> Void = {}) async throws -> Double {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return 1 }
        let resolved: AudioDeliveryFormat? = if let delivery { delivery } else {
            try await self.delivery(for: track, in: nil, ceilingDB: AudioTruePeak.defaultCeilingDB)
        }
        guard let resolved else { return 1 }
        if let measured = analysis?.gain(for: track.trackID, edits: edits, delivery: resolved) { return measured }
        let replacements = if let voiceReplacements { voiceReplacements }
            else if !edits.voiceReplacements.isEmpty { try await VoiceReplacementMixer.load(edits.voiceReplacements) }
            else { [VoiceReplacementMixer.LoadedSource]() }
        let labels = channelLabels(for: try await track.load(.formatDescriptions).first)
        let duration = try await asset.load(.duration)
        let input = LoudnessInput.track(asset: asset, track: track, duration: duration, boundaries: boundaries)
        return try await measureTrack(input, edits: edits, delivery: resolved, channelLabels: labels, engines: engines,
                                      tapes: tapes ?? AudioStageTapes(), voiceReplacements: replacements,
                                      recordProgress: recordProgress).gain
    }

    /// Retimed PCM is measured on its edited grid, which has its own normalization gain.
    static func gain(for input: RetimedAudioExportInput, edits: AudioEdits, delivery: AudioDeliveryFormat,
                     engines: AudioProcessor.Engines = .automatic, tapes: AudioStageTapes? = nil,
                     voiceReplacements: [VoiceReplacementMixer.LoadedSource]? = nil,
                     recordProgress: @escaping @Sendable () -> Void = {}) async throws -> Double {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return 1 }
        let replacements = if let voiceReplacements { voiceReplacements }
            else if !edits.voiceReplacements.isEmpty { try await VoiceReplacementMixer.load(edits.voiceReplacements) }
            else { [VoiceReplacementMixer.LoadedSource]() }
        let labels = channelLabels(for: try await input.track.load(.formatDescriptions).first)
        return try await measureTrack(.retimed(input), edits: edits, delivery: delivery,
                                      channelLabels: labels, engines: engines, tapes: tapes ?? AudioStageTapes(),
                                      voiceReplacements: replacements, recordProgress: recordProgress).gain
    }

    /// Integrated loudness of the PCM the delivery's output stage produces for the full edits, the
    /// manual trim included, with `gain` as the normalization gain and the limiter at the delivery's
    /// ceiling. Nil when the programme reads below the absolute gate.
    static func deliveredLoudnessLUFS(of track: AVAssetTrack, asset: AVAsset, edits: AudioEdits, gain: Double,
                                      delivery: AudioDeliveryFormat,
                                      engines: AudioProcessor.Engines = .automatic, boundaries: BoundaryPlan,
                                      tapes: AudioStageTapes? = nil,
                                      voiceReplacements: [VoiceReplacementMixer.LoadedSource]? = nil,
                                      recordProgress: @escaping @Sendable () -> Void = {}) async throws -> Double? {
        let replacements = if let voiceReplacements { voiceReplacements }
            else if !edits.voiceReplacements.isEmpty && !edits.silencesTrack { try await VoiceReplacementMixer.load(edits.voiceReplacements) }
            else { [VoiceReplacementMixer.LoadedSource]() }
        let labels = channelLabels(for: try await track.load(.formatDescriptions).first)
        let duration = try await asset.load(.duration)
        let input = LoudnessInput.track(asset: asset, track: track, duration: duration, boundaries: boundaries)
        return try await meterDelivered(input, edits: edits, gain: gain, delivery: delivery,
                                        channelLabels: labels, engines: engines, tapes: tapes,
                                        voiceReplacements: replacements, recordProgress: recordProgress)
    }

    static func deliveredLoudnessLUFS(of input: RetimedAudioExportInput, edits: AudioEdits, gain: Double,
                                      delivery: AudioDeliveryFormat, engines: AudioProcessor.Engines = .automatic,
                                      tapes: AudioStageTapes? = nil,
                                      voiceReplacements: [VoiceReplacementMixer.LoadedSource]? = nil,
                                      recordProgress: @escaping @Sendable () -> Void = {}) async throws -> Double? {
        let replacements = if let voiceReplacements { voiceReplacements }
            else if !edits.voiceReplacements.isEmpty && !edits.silencesTrack { try await VoiceReplacementMixer.load(edits.voiceReplacements) }
            else { [VoiceReplacementMixer.LoadedSource]() }
        let labels = channelLabels(for: try await input.track.load(.formatDescriptions).first)
        return try await meterDelivered(.retimed(input), edits: edits, gain: gain, delivery: delivery,
                                        channelLabels: labels, engines: engines, tapes: tapes,
                                        voiceReplacements: replacements, recordProgress: recordProgress)
    }

    private enum LoudnessInput: @unchecked Sendable {
        case track(asset: AVAsset, track: AVAssetTrack, duration: CMTime, boundaries: BoundaryPlan)
        case retimed(RetimedAudioExportInput)

        func endFrame(rate: Double) -> Int64? {
            switch self {
            case let .track(_, _, duration, _): AudioExportRenderer.frameIndex(of: duration, rate: rate)
            case let .retimed(input): input.plan.totalFrames
            }
        }

        func tapeKey(edits: AudioEdits, delivery: AudioDeliveryFormat,
                     engines: AudioProcessor.Engines) -> AudioStageTape.Key {
            switch self {
            case let .track(_, track, _, boundaries):
                AudioStageTape.Key(track: track, edit: .track(range: nil, boundaries: boundaries), edits: edits,
                                   delivery: delivery, engines: engines)
            case let .retimed(input):
                AudioStageTape.Key(track: input.track, edit: .init(input), edits: edits, delivery: delivery,
                                   engines: engines)
            }
        }

        func makeSource(delivery: AudioDeliveryFormat,
                        voiceReplacements: [VoiceReplacementMixer.LoadedSource]) throws -> (AudioSampleSource, BoundaryTapMonitor?) {
            let base: AudioSampleSource
            let monitor: BoundaryTapMonitor?
            let levels: ShotLevels
            switch self {
            case let .track(asset, track, _, boundaries):
                levels = boundaries.levels
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: delivery.decodeSettings)
                let boundaryMix = try AudioEditing.boundaryMix(for: track, plan: boundaries)
                output.audioMix = boundaryMix?.mix
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else { throw LuttyError.message("Could not decode this audio track.") }
                reader.add(output)
                base = AssetReaderAudioSource(reader: reader, output: output)
                monitor = boundaryMix?.monitor
            case let .retimed(input):
                levels = input.plan.levels
                base = try input.makeSource(delivery: delivery)
                monitor = nil
            }
            if !voiceReplacements.isEmpty {
                let mixer = try VoiceReplacementMixer.prepare(voiceReplacements, rate: delivery.sampleRate,
                                                              channels: delivery.sourceChannels,
                                                              clipEndFrame: endFrame(rate: delivery.sampleRate))
                return (try VoiceReplacementSampleSource(inner: base, mixer: mixer, levels: levels, delivery: delivery), monitor)
            }
            return (base, monitor)
        }
    }

    private static func meterDelivered(_ input: LoudnessInput, edits: AudioEdits, gain: Double,
                                       delivery: AudioDeliveryFormat, channelLabels: [AudioChannelLabel]?,
                                       engines: AudioProcessor.Engines, tapes: AudioStageTapes?,
                                       voiceReplacements: [VoiceReplacementMixer.LoadedSource],
                                       recordProgress: @Sendable () -> Void,
                                       on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.loudness.delivered"))
        throws -> Double? {
        try measurePass(input, edits: edits, normalizedGain: gain, delivery: delivery,
                        channelLabels: channelLabels, engines: engines, tapes: tapes,
                        voiceReplacements: voiceReplacements, recordProgress: recordProgress)?.integratedLUFS
    }

    private static func measureTrack(_ input: LoudnessInput, edits: AudioEdits, delivery: AudioDeliveryFormat,
                                     channelLabels: [AudioChannelLabel]?, engines: AudioProcessor.Engines,
                                     tapes: AudioStageTapes,
                                     voiceReplacements: [VoiceReplacementMixer.LoadedSource],
                                     recordProgress: @Sendable () -> Void = {},
                                     on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.loudness"))
        throws -> (gain: Double, integratedLUFS: Double?) {
        let source = edits.loudnessSource
        let target = edits.resolvedLoudnessTarget.lufs
        func pass(_ edits: AudioEdits, normalizedGain: Double? = nil, recordsTape: Bool = true) throws -> AudioLoudnessMeter? {
            try measurePass(input, edits: edits, normalizedGain: normalizedGain, delivery: delivery,
                            channelLabels: channelLabels, engines: engines, tapes: tapes,
                            voiceReplacements: voiceReplacements, recordsTape: recordsTape,
                            recordProgress: recordProgress)
        }
        let measured = try pass(source)
        var reference = measured
        // A very quiet signal can fall below the absolute gate with the expander enabled.
        // Estimate an initial boost before expansion in that case, then measure again at output level.
        if measured?.integratedLUFS == nil, source.noiseReduction > 0 {
            var unexpanded = source
            unexpanded.noiseReduction = 0
            // Without RNNoise this replays the same tape. With it the audio differs, and only this pass needs it.
            reference = try pass(unexpanded, recordsTape: false)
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

    /// The chain for one pass over a track: one that replays its tape, or one that needs the decoded track and, with
    /// `records`, tapes it for the next pass.
    static func passRenderer(edits: AudioEdits, gain: Double, delivery: AudioDeliveryFormat,
                             channelLabels: [AudioChannelLabel]?, limits: Bool = true,
                             engines: AudioProcessor.Engines = .automatic, key: AudioStageTape.Key?,
                             tapes: AudioStageTapes?, records: Bool) throws -> AudioExportRenderer {
        let tape = key.flatMap { tapes?.tape(for: $0) }
        if let tape, let renderer = try AudioExportRenderer.replaying(
            tape, edits: edits, gain: gain, delivery: delivery, channelLabels: channelLabels, limits: limits) {
            return renderer
        }
        let renderer = try AudioExportRenderer(edits: edits, gain: gain, delivery: delivery,
                                               channelLabels: channelLabels, limits: limits, engines: engines)
        if records, tape == nil, let key, let tapes { renderer.record(into: tapes, key: key) }
        return renderer
    }

    /// Each pass opens its own PCM source at the delivery rate, or replays the tape of an earlier pass. The renderer compensates for chain
    /// latency and maps the channels before metering up to the full edited end on that sample grid.
    private static func measurePass(_ input: LoudnessInput, edits: AudioEdits, normalizedGain: Double?,
                                    delivery: AudioDeliveryFormat, channelLabels: [AudioChannelLabel]?,
                                    engines: AudioProcessor.Engines, tapes: AudioStageTapes?,
                                    voiceReplacements: [VoiceReplacementMixer.LoadedSource],
                                    recordsTape: Bool = true,
                                    recordProgress: @Sendable () -> Void = {}) throws -> AudioLoudnessMeter? {
        let renderer = try passRenderer(edits: edits, gain: normalizedGain ?? 1, delivery: delivery,
                                        channelLabels: channelLabels, limits: normalizedGain != nil, engines: engines,
                                        key: input.tapeKey(edits: edits, delivery: delivery, engines: engines),
                                        tapes: tapes, records: recordsTape)
        var meter = AudioLoudnessMeter(rate: delivery.sampleRate, channels: renderer.outputChannels,
                                       channelWeights: renderer.outputWeights)
        var next: Int64?
        var received = false
        let channels = renderer.outputChannels
        let endFrame = input.endFrame(rate: delivery.sampleRate)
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
        try Task.checkCancellation()
        if renderer.isReplaying {
            while try renderer.replayNext(into: sink) {
                try Task.checkCancellation()
                recordProgress()
            }
            return received ? meter : nil
        }
        let (source, monitor) = try input.makeSource(delivery: delivery, voiceReplacements: voiceReplacements)
        defer { source.cancel() }
        try source.start()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = source.next() else { return false }
            try Task.checkCancellation()
            try renderer.render(sample, into: sink)
            recordProgress()
            return true
        }) {}
        try Task.checkCancellation()
        if let error = source.error { throw error }
        if case .retimed = input, !source.completed {
            throw LuttyError.message("Retimed audio stopped before the edited end.")
        }
        try monitor?.check()
        try renderer.finish(into: sink)
        if source.completed { renderer.commitRecording() }
        return received ? meter : nil
    }

    private static func read(_ source: AudioSampleSource, body: (
        CMSampleBuffer, UnsafeMutableAudioBufferListPointer, AudioStreamBasicDescription
    ) throws -> Void) throws {
        try Task.checkCancellation()
        defer { source.cancel() }
        try source.start()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = source.next() else { return false }
            if let description = sample.formatDescription,
               let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                try sample.withAudioBufferList { buffers, _ in try body(sample, buffers, format) }
            }
            return true
        }) {}
        try Task.checkCancellation()
        if let error = source.error { throw error }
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

/// What a processing preview tap renders ahead from.
struct AudioPreviewSource: @unchecked Sendable {
    /// The track's channel layout, used when the tap's channel count matches `layoutChannels`.
    let layout: Data?
    let layoutChannels: Int?
    /// A timing carrier supplies ranges and frame counts. Its PCM is never played.
    let silencesFallback: Bool
    let startingAt: CMTime
    let makeFeed: (_ rate: Double, _ channels: Int) throws -> AudioPreviewFeed

    init(layout: Data?, layoutChannels: Int?, silencesFallback: Bool = false, startingAt: CMTime = .zero,
         makeFeed: @escaping (_ rate: Double, _ channels: Int) throws -> AudioPreviewFeed) {
        self.layout = layout
        self.layoutChannels = layoutChannels
        self.silencesFallback = silencesFallback
        self.startingAt = startingAt
        self.makeFeed = makeFeed
    }

    fileprivate static func retimed(_ input: RetimedAudioExportInput, delivery: AudioDeliveryFormat,
                                    startingAt: CMTime, liveLevels: LiveShotLevels,
                                    voiceReplacements: [VoiceReplacementMixer.LoadedSource] = []) -> Self {
        AudioPreviewSource(layout: delivery.sourceLayout, layoutChannels: delivery.sourceChannels,
                           silencesFallback: true, startingAt: startingAt) { rate, channels in
            guard rate == delivery.sampleRate, channels == delivery.sourceChannels else {
                throw AudioPreviewFeedError.unexpectedLayout
            }
            let feed = try input.makePlaybackFeed(delivery: delivery, liveLevels: liveLevels)
            guard !voiceReplacements.isEmpty else { return feed }
            let mixer = try VoiceReplacementMixer.prepare(voiceReplacements, rate: rate, channels: channels,
                                                          clipEndFrame: input.plan.totalFrames)
            return VoiceReplacementPreviewFeed(feed, mixer: mixer, levels: ShotLevelGain(.none, live: liveLevels, rate: rate),
                                               channels: channels)
        }
    }

    fileprivate static func silentCarrier(reason: Error) -> Self {
        AudioPreviewSource(layout: nil, layoutChannels: nil, silencesFallback: true) { _, _ in throw reason }
    }

    static func track(_ track: AVAssetTrack, of asset: AVAsset, duration: CMTime,
                      description: CMAudioFormatDescription?, boundaries: AudioEditing.BoundaryPlan,
                      liveLevels: LiveShotLevels? = nil,
                      voiceReplacements: [VoiceReplacementMixer.LoadedSource] = []) -> Self {
        let live = liveLevels ?? LiveShotLevels(boundaries.levels)
        let layout = description.flatMap(AudioDeliveryFormat.layoutData(of:))
        let layoutChannels = AudioEditing.channelCount(of: description)
        return AudioPreviewSource(layout: layout, layoutChannels: layoutChannels,
                                  silencesFallback: !voiceReplacements.isEmpty) { rate, channels in
            // A tap only for fades. Without them the feed itself applies the volumes, so a volume can change from
            // 0 dB while playing without a new mix.
            let assetFeed = AudioPreviewAssetFeed(asset: asset, track: track, duration: duration, rate: rate, channels: channels,
                                                  layout: layoutChannels == channels ? layout : nil) {
                guard boundaries.hasFades else { return nil }
                return try AudioEditing.boundaryMix(for: track, plan: boundaries, liveLevels: live)
                    .map { ($0.mix, $0.monitor.check) }
            }
            let feed: AudioPreviewFeed = boundaries.hasFades
                ? assetFeed
                : ShotLevelFeed(assetFeed, live: live, rate: rate, channels: channels)
            guard !voiceReplacements.isEmpty else { return feed }
            let mixer = try VoiceReplacementMixer.prepare(voiceReplacements, rate: rate, channels: channels,
                                                          clipEndFrame: AudioExportRenderer.frameIndex(of: duration, rate: rate))
            return VoiceReplacementPreviewFeed(feed, mixer: mixer, levels: ShotLevelGain(.none, live: live, rate: rate),
                                               channels: channels)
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
/// has not produced in time crossfade to the tap's treated source, or to silence for a timing carrier.
/// Without a source the chain runs in the callback and its output trails by `latencySeconds`.
/// Unsupported formats are reported through `issue` and play silence for a timing carrier.
final class AudioPlayerTap: @unchecked Sendable {
    private struct ParameterState: Sendable {
        var edits: AudioEdits
        var gain: Double
        /// Whether any shot has a volume, which can raise peaks with neutral edits.
        var hasLevels: Bool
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
        let crossfades: Bool

        init(renderer: AudioExportRenderer, parameters: OSAllocatedUnfairLock<ParameterState>, applied: UInt64,
             crossfades: Bool) {
            self.crossfades = crossfades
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
            renderer.update(edits: latest.edits, gain: latest.gain, limitsAlways: crossfades || latest.hasLevels)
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
    private let liveLevels: LiveShotLevels
    /// The shot volumes for audio this tap fades itself. Made for the prepared rate.
    private var levelGain = ShotLevelGain(.none, rate: 48_000)
    private let channelLabels: [AudioChannelLabel]?
    /// Built off the render thread for the track's native format. The tap's prepare callback reuses
    /// them when the processing format matches and otherwise builds the same topology for it.
    private let prebuiltStages: AudioProcessorStages?
    private let topology: AudioProcessor.Topology
    private let voiceReplacements: [VoiceReplacement]
    private let channelCount: Int?
    private let previewSource: AudioPreviewSource?
    private var silencesFallback: Bool { previewSource?.silencesFallback == true }
    /// For readers, which drive the tap faster than real time: wait for the renderer, within each
    /// slice's duration. The player's thread never waits.
    private let waitsForRenderer: Bool
    /// Overrides the wait per slice, in seconds, for tests that drive the tap without a deadline.
    var rendererWaitLimit: Double?
    /// How long a reader's first slice waits without new rendered frames before it goes on without them, in seconds.
    var rendererStallLimit = 10.0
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
                 processes: Bool, previewSource: AudioPreviewSource?, waitsForRenderer: Bool, liveLevels: LiveShotLevels?) {
        let live = liveLevels ?? LiveShotLevels(boundaries.levels)
        self.liveLevels = live
        self.parameterLock = OSAllocatedUnfairLock(initialState: ParameterState(
            edits: edits, gain: gain, hasLevels: live.levels.isActive, version: 1))
        self.meterOutput = meterOutput
        self.processes = processes
        self.boundaries = boundaries
        self.channelLabels = channelLabels
        self.prebuiltStages = stages
        self.topology = stages?.topology ?? .basic
        self.voiceReplacements = edits.voiceReplacements
        self.channelCount = stages?.channels ?? channels ?? channelLabels?.count
        self.previewSource = processes ? previewSource : nil
        self.waitsForRenderer = waitsForRenderer
    }

    deinit {
        renderer?.stop()
        freeScratch()
    }

    func accommodates(_ edits: AudioEdits) -> Bool {
        guard voiceReplacements == edits.voiceReplacements else { return false }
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

    func update(edits: AudioEdits, gain: Double?, hasLevels: Bool) {
        parameterLock.withLock { state in
            state.edits = edits
            state.hasLevels = hasLevels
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
                               previewSource: AudioPreviewSource? = nil, waitsForRenderer: Bool = false,
                               liveLevels: LiveShotLevels? = nil)
        throws -> (tap: MTAudioProcessingTap, client: AudioPlayerTap) {
        let client = makeClient(edits: edits, gain: gain, boundaries: boundaries, channelLabels: channelLabels,
                                channels: channels, meterOutput: meterOutput, stages: stages, processes: processes,
                                previewSource: previewSource, waitsForRenderer: waitsForRenderer, liveLevels: liveLevels)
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
                           previewSource: AudioPreviewSource? = nil, waitsForRenderer: Bool = false,
                           liveLevels: LiveShotLevels? = nil) -> AudioPlayerTap {
        AudioPlayerTap(edits: edits, gain: gain, boundaries: boundaries, channelLabels: channelLabels,
                       channels: channels, meterOutput: meterOutput, stages: stages, processes: processes,
                       previewSource: previewSource, waitsForRenderer: waitsForRenderer, liveLevels: liveLevels)
    }

    private static func client(for tap: MTAudioProcessingTap) -> AudioPlayerTap {
        Unmanaged<AudioPlayerTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    // MARK: Callbacks

    /// Invalidates every prepared value first, so a format that fails validation never reuses an older one.
    func prepare(maxFrames: Int, format pcm: AudioStreamBasicDescription) {
        unprepare()
        guard let format = AudioTapFormat(pcm, maxFrames: maxFrames, latency: 0) else {
            let message = silencesFallback ? "Retimed audio is silent in this playback format."
                : "This audio format plays without adjustments."
            issueLock.withLock { $0 = message }
            return
        }
        levelGain = ShotLevelGain(boundaries.levels, live: liveLevels, rate: format.rate)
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
            // Crossfades and shot volumes can raise peaks with neutral edits, so they keep the limiter engaged.
            let crossfades = !boundaries.crossfades.isEmpty
            let limitsAlways = crossfades || snapshot.hasLevels
            let limits = meterOutput || snapshot.edits.hasProcessorEdits || topology != .basic || limitsAlways
            if let previewSource {
                do {
                    let feed = try previewSource.makeFeed(format.rate, channels)
                    let layout = previewSource.layoutChannels == channels ? previewSource.layout : nil
                    let delivery = AudioDeliveryFormat(sampleRate: format.rate, sourceChannels: channels,
                                                       outputChannels: channels,
                                                       ceilingDB: AudioTruePeak.defaultCeilingDB,
                                                       sourceLayout: layout, aac: nil)
                    let chain = try AudioExportRenderer(edits: snapshot.edits, gain: snapshot.gain, delivery: delivery,
                                                        channelLabels: channelLabels, limits: limits,
                                                        limitsAlways: limitsAlways, engines: .basic, stages: stages,
                                                        failsOnVoiceError: false)
                    chain.measuresOutput = meterOutput
                    // An asset reader can consume several render blocks in one decode call. Prime
                    // its ring before the first callback while keeping the player's lead short.
                    let readerLead = waitsForRenderer ? Int(min(96_000, format.rate * 2)) : 0
                    let preview = AudioPreviewRenderer(channels: channels, maxFrames: maxFrames,
                                                       latencyFrames: chain.latencyFrames, minimumLead: readerLead)
                    let initialFrame = AudioExportRenderer.frameIndex(of: previewSource.startingAt, rate: format.rate) ?? 0
                    preview.start(feed: feed, chain: PreviewChain(renderer: chain, parameters: parameterLock,
                                                                  applied: snapshot.version, crossfades: crossfades),
                                  initialFrame: max(0, initialFrame))
                    if waitsForRenderer { preview.waitUntilReady(frames: preview.lead, stallLimit: rendererStallLimit) }
                    renderer = preview
                    latency = chain.latencyFrames
                    engines = AudioCleanupEngines(neuralDenoise: chain.usesNeuralDenoise,
                                                  voiceIsolation: chain.usesVoiceIsolation)
                } catch {
                    let message = silencesFallback ? "Retimed preview is silent" : "Preview plays without adjustments"
                    issue = "\(message): \(error.localizedDescription)"
                }
            } else {
                let chain = AudioProcessor(edits: snapshot.edits, rate: format.rate, channels: channels,
                                           normalizedGain: snapshot.gain, applyLimiter: limits,
                                           limitsAlways: limitsAlways, channelLabels: channelLabels, stages: stages)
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
            let source = pull(frames, output)
            flags.pointee = source.flags
            if self.format != nil {
                issueLock.withLock { $0 = "The audio slice does not match its prepared format." }
            }
            // The audio queue fills any unreturned frames with silence, even for unknown formats.
            return silencesFallback ? 0 : source.frames
        }
        if !silencesFallback && (!processes || (renderer == nil && processor == nil)) {
            let source = pull(frames, output)
            flags.pointee = source.flags
            guard source.status == noErr else { return 0 }
            applyBoundaries(to: output, frames: source.frames, start: source.timeRange.start, rate: format.rate)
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
        if silencesFallback {
            format.clear(offset: 0, frames: source.frames)
        } else if source.frames == 0 {
            return 0
        }
        if let renderer {
            renderAhead(renderer, source: source, format: format)
        } else if processor != nil {
            renderInCallback(source: source, format: format)
        }
        return format.deliver(offset: 0, frames: source.frames, to: output)
    }

    /// Replaces the slice with the renderer's processed audio of the same timeline frames.
    private func renderAhead(_ renderer: AudioPreviewRenderer, source: AudioTapPull, format: AudioTapFormat) {
        let range = source.timeRange
        let start: Int64?
        if silencesFallback {
            let position = CMTimeConvertScale(range.start, timescale: CMTimeScale(format.rate),
                                              method: .roundHalfAwayFromZero)
            start = TimelineTimeMath.isTimelineTime(position) && position.value >= 0
                && position.value <= Int64.max - Int64(renderer.capacity) - Int64(source.frames) ? position.value : nil
        } else {
            start = AudioExportRenderer.frameIndex(of: range.start, rate: format.rate)
        }
        guard let start, range.duration.isNumeric, range.duration > .zero, source.frames > 0,
              let renderScratch else {
            // The player sends silence without a timeline span while it starts or completes a seek;
            // its time is where the next slice will start.
            if let start { renderer.expect(start) }
            return
        }
        if let latest = parameterLock.withLockIfAvailable({ $0 }) { updateSourceTreatment(latest) }
        // A reader bypasses a tap whose callback takes longer than its slice lasts.
        let deadline = waitsForRenderer
            ? CACurrentMediaTime() + (rendererWaitLimit ?? 0.8 * Double(source.frames) / format.rate) : nil
        let missing = renderer.fill(format.sliceStorage, frames: source.frames, start: start,
                                    newStream: source.flags & kMTAudioProcessingTapFlag_StartOfStream != 0,
                                    scratch: renderScratch, sourceWasLast: &sourceWasLast, deadline: deadline,
                                    treatSource: { offset, count in
                                        if !silencesFallback {
                                            treatSource(format: format, offset: offset, count: count, start: start + Int64(offset))
                                        }
                                    },
                                    meter: { reading in
                                        guard meterOutput else { return }
                                        var reading = reading
                                        let now = CACurrentMediaTime()
                                        reading.timestamp = now
                                        publish(reading, now: now)
                                    })
        // A player is expected to fall back to its source for a moment. A reader's output is meant to be exact.
        if waitsForRenderer, missing > 0 {
            _ = issueLock.withLockIfAvailable { $0 = $0 ?? "Some audio was read before its adjustments were ready." }
        }
    }

    /// Without a source the chain processes the slice in place; its output trails by its latency.
    private func renderInCallback(source: AudioTapPull, format: AudioTapFormat) {
        let latest = parameterLock.withLockIfAvailable { state -> ParameterState? in
            guard state.version != appliedVersion else { return nil }
            return state
        }
        if let latest = latest ?? nil {
            appliedVersion = latest.version
            processor?.update(edits: latest.edits, normalizedGain: latest.gain,
                              limitsAlways: !boundaries.crossfades.isEmpty || latest.hasLevels)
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

    private func applyBoundaries(to buffers: UnsafeMutableAudioBufferListPointer, frames: Int, start: CMTime, rate: Double) {
        if let frame = AudioExportRenderer.frameIndex(of: start, rate: rate) { levelGain.refresh(at: frame) }
        AudioEditing.applyBoundaries(boundaries, levels: levelGain, to: buffers, frames: frames, start: start, rate: rate)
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
        applyBoundaries(to: format.region(offset: offset, frames: count), frames: count,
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
            applyBoundaries(to: format.region(offset: 0, frames: result.frames), frames: result.frames,
                            start: result.timeRange.start, rate: format.rate)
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
