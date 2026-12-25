@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
import LuttyAudio

/// High-level Match Audio clip profiler combining deterministic track selection,
/// `AnalysisCache` persistence, and pre-user-DSP edited/retimed PCM measurement.
public enum AudioMatchProfiler {
    public static let featureID = "audio.profile"
    public static let timeMapFeatureID = "audio.profile.timemap"
    public static let modelID = "native-dsp"
    public static let modelVersion = "1"
    public static let schemaVersion = 2

    /// Measured profile together with track-selection metadata, source revision, and cache status.
    public struct Result: Codable, Equatable, Sendable {
        public let url: URL
        public let profile: AudioMatchProfile
        public let selectedTrack: AudioTrackSelection.TrackInfo?
        public let availableTracks: [AudioTrackSelection.TrackInfo]
        public let sourceRevision: UnifyFileFingerprint?
        public let snapshotToken: String
        public let cacheHit: Bool

        public init(
            url: URL,
            profile: AudioMatchProfile,
            selectedTrack: AudioTrackSelection.TrackInfo?,
            availableTracks: [AudioTrackSelection.TrackInfo],
            sourceRevision: UnifyFileFingerprint?,
            snapshotToken: String,
            cacheHit: Bool
        ) {
            self.url = url
            self.profile = profile
            self.selectedTrack = selectedTrack
            self.availableTracks = availableTracks
            self.sourceRevision = sourceRevision
            self.snapshotToken = snapshotToken
            self.cacheHit = cacheHit
        }
    }

    /// Profiles one local media clip on its selected primary (or preferred) audio track over `timeline`.
    ///
    /// - Parameters:
    ///   - url: Local file URL of the media clip.
    ///   - timeline: Edited timeline to measure (`rippleDelete` is normalized out as a UI-only flag).
    ///   - voiceReplacements: The clip's replaced voices, measured in place of the words they cover.
    ///   - preferredTrackID: Optional explicit audio track ID overriding automatic primary-track selection.
    ///   - useCache: When `true`, reads and writes `AnalysisCache.shared`. When `false`, skips cache reads and writes.
    public static func profile(
        url: URL,
        timeline: TimelineEdits = TimelineEdits(),
        voiceReplacements: [VoiceReplacement] = [],
        preferredTrackID: CMPersistentTrackID? = nil,
        useCache: Bool = true
    ) async throws -> Result {
        try await profile(
            url: url,
            timeline: timeline,
            voiceReplacements: voiceReplacements,
            preferredTrackID: preferredTrackID,
            cache: useCache ? .shared : nil
        )
    }

    /// Internal/package entry point allowing callers and tests to inject a dedicated `AnalysisCache` or `nil`.
    package static func profile(
        url: URL,
        timeline: TimelineEdits = TimelineEdits(),
        voiceReplacements: [VoiceReplacement] = [],
        preferredTrackID: CMPersistentTrackID? = nil,
        cache: AnalysisCache? = .shared
    ) async throws -> Result {
        try Task.checkCancellation()
        guard url.isFileURL else {
            throw LuttyError.message("Clip URL must be a local file URL.")
        }

        let standardized = url.standardizedFileURL
        var normalized = timeline
        normalized.rippleDelete = true

        let sourceRevision = UnifyFileFingerprint.resolved(standardized)
        let sourceFingerprint = SourceFingerprint(standardized)

        let original = try await MediaFormats.prepareVideoAsset(
            standardized,
            preciseTiming: normalized.changesPlayback
        )
        let selection = try await AudioTrackSelection.select(
            in: original,
            preferredTrackID: preferredTrackID
        )

        let trackInfo: AudioTrackSelection.TrackInfo
        let selectedTrack: AVAssetTrack
        switch selection.decision {
        case .noAudio:
            return Result(
                url: standardized,
                profile: .silent,
                selectedTrack: nil,
                availableTracks: selection.allTracks,
                sourceRevision: sourceRevision,
                snapshotToken: "track:none",
                cacheHit: false
            )
        case .ambiguous(let candidates, _):
            throw AudioTrackSelection.SelectionError.ambiguous(url: standardized, candidates: candidates)
        case .invalidPreferredTrack(let requested, let available):
            throw AudioTrackSelection.SelectionError.invalidPreferredTrack(
                url: standardized,
                trackID: requested,
                available: available
            )
        case .selected(let info):
            guard let track = selection.track else {
                throw LuttyError.message("Selected audio track is unavailable.")
            }
            trackInfo = info
            selectedTrack = track
        }

        let snapshotToken = "track:\(trackInfo.trackID)"
        let cacheKey: AnalysisCacheKey?
        if let sourceFingerprint {
            let params = CacheParameters(trackID: trackInfo.trackID, timeline: normalized,
                                         voiceReplacements: voiceReplacements)
            cacheKey = try? AnalysisCacheKey(
                source: sourceFingerprint,
                featureID: Self.featureID,
                modelID: Self.modelID,
                modelVersion: Self.modelVersion,
                parameters: params,
                schemaVersion: Self.schemaVersion
            )
        } else {
            cacheKey = nil
        }

        var snapshot: AnalysisCache.Snapshot?
        if let cache, let key = cacheKey {
            try Task.checkCancellation()
            snapshot = try? cache.get([key])
            if let data = snapshot?.hits[key],
               SourceFingerprint(standardized) == sourceFingerprint,
               let cached = try? JSONDecoder().decode(AudioMatchProfile.self, from: data) {
                return Result(
                    url: standardized,
                    profile: cached,
                    selectedTrack: trackInfo,
                    availableTracks: selection.allTracks,
                    sourceRevision: sourceRevision,
                    snapshotToken: snapshotToken,
                    cacheHit: true
                )
            }
        }

        try Task.checkCancellation()
        let measured: AudioMatchProfile
        if !normalized.changesPlayback {
            measured = try await AudioMatchEditedPCM.measure(
                asset: original, track: selectedTrack, levels: try await resolvedCuts(of: normalized, in: original).levels,
                voiceReplacements: voiceReplacements)
        } else if normalized.hasRetimeEdits {
            let frames = try await VideoFrameTimeline.load(from: standardized)
            let segments = try await frames.retimedSegments(for: normalized)
            measured = try await AudioMatchEditedPCM.measure(
                asset: original,
                track: selectedTrack,
                segments: segments,
                transitions: normalized.resolvedTransitions(
                    segments: segments, sourceDuration: try await original.load(.duration)),
                voiceReplacements: voiceReplacements
            )
        } else {
            let composition = try await normalized.asset(from: original)
            let matchedCompTrack = try await resolveCompositionAudioTrack(
                in: composition,
                original: original,
                selectedTrackID: selectedTrack.trackID
            )
            let cuts = try await resolvedCuts(of: normalized, in: original)
            measured = try await AudioMatchEditedPCM.measure(
                asset: composition,
                track: matchedCompTrack,
                transitions: cuts.transitions,
                levels: cuts.levels,
                voiceReplacements: voiceReplacements
            )
        }

        if let cache, let key = cacheKey,
           SourceFingerprint(standardized) == sourceFingerprint,
           let encoded = try? JSONEncoder().encode(measured) {
            try? cache.put(encoded, for: key, generation: snapshot?.generation)
        }

        return Result(
            url: standardized,
            profile: measured,
            selectedTrack: trackInfo,
            availableTracks: selection.allTracks,
            sourceRevision: sourceRevision,
            snapshotToken: snapshotToken,
            cacheHit: false
        )
    }

    /// Profiles one local media clip on its selected primary (or preferred) audio track over an edited
    /// `TimelineTimeMap` (cuts, trims, speeds, ramps, holds, gaps, shot volumes, and transitions),
    /// caching through `AnalysisCache`.
    public static func profile(
        url: URL,
        timeMap: TimelineTimeMap?,
        preferredTrackID: CMPersistentTrackID? = nil,
        useCache: Bool = true
    ) async throws -> Result {
        try await profile(
            url: url,
            timeMap: timeMap,
            preferredTrackID: preferredTrackID,
            cache: useCache ? .shared : nil
        )
    }

    /// Package entry point allowing callers and tests to inject a dedicated `AnalysisCache` or `nil`.
    package static func profile(
        url: URL,
        timeMap: TimelineTimeMap?,
        preferredTrackID: CMPersistentTrackID? = nil,
        cache: AnalysisCache? = .shared
    ) async throws -> Result {
        guard let timeMap, !isIdentityTimeMap(timeMap) else {
            return try await profile(
                url: url,
                timeline: TimelineEdits(),
                preferredTrackID: preferredTrackID,
                cache: cache
            )
        }
        try Task.checkCancellation()
        guard url.isFileURL else {
            throw LuttyError.message("Clip URL must be a local file URL.")
        }

        let standardized = url.standardizedFileURL
        let sourceRevision = UnifyFileFingerprint.resolved(standardized)
        let sourceFingerprint = SourceFingerprint(standardized)

        let original = try await MediaFormats.prepareVideoAsset(standardized, preciseTiming: true)
        let selection = try await AudioTrackSelection.select(
            in: original,
            preferredTrackID: preferredTrackID
        )

        let trackInfo: AudioTrackSelection.TrackInfo
        let selectedTrack: AVAssetTrack
        switch selection.decision {
        case .noAudio:
            return Result(
                url: standardized,
                profile: .silent,
                selectedTrack: nil,
                availableTracks: selection.allTracks,
                sourceRevision: sourceRevision,
                snapshotToken: "track:none",
                cacheHit: false
            )
        case .ambiguous(let candidates, _):
            throw AudioTrackSelection.SelectionError.ambiguous(url: standardized, candidates: candidates)
        case .invalidPreferredTrack(let requested, let available):
            throw AudioTrackSelection.SelectionError.invalidPreferredTrack(
                url: standardized,
                trackID: requested,
                available: available
            )
        case .selected(let info):
            guard let track = selection.track else {
                throw LuttyError.message("Selected audio track is unavailable.")
            }
            trackInfo = info
            selectedTrack = track
        }

        let snapshotToken = "track:\(trackInfo.trackID)"
        let cacheKey: AnalysisCacheKey?
        if let sourceFingerprint {
            let params = TimeMapCacheParameters(trackID: trackInfo.trackID, timeMap: timeMap)
            cacheKey = try? AnalysisCacheKey(
                source: sourceFingerprint,
                featureID: Self.timeMapFeatureID,
                modelID: Self.modelID,
                modelVersion: Self.modelVersion,
                parameters: params,
                schemaVersion: Self.schemaVersion
            )
        } else {
            cacheKey = nil
        }

        var snapshot: AnalysisCache.Snapshot?
        if let cache, let key = cacheKey {
            try Task.checkCancellation()
            snapshot = try? cache.get([key])
            if let data = snapshot?.hits[key],
               SourceFingerprint(standardized) == sourceFingerprint,
               let cached = try? JSONDecoder().decode(AudioMatchProfile.self, from: data) {
                return Result(
                    url: standardized,
                    profile: cached,
                    selectedTrack: trackInfo,
                    availableTracks: selection.allTracks,
                    sourceRevision: sourceRevision,
                    snapshotToken: snapshotToken,
                    cacheHit: true
                )
            }
        }

        try Task.checkCancellation()
        let measured: AudioMatchProfile
        if timeMap.segments.isEmpty || timeMap.editedDuration <= .zero {
            measured = .silent
        } else {
            measured = try await AudioMatchEditedPCM.measure(
                asset: original,
                track: selectedTrack,
                segments: timeMap.segments,
                transitions: timeMap.transitions
            )
        }

        if let cache, let key = cacheKey,
           SourceFingerprint(standardized) == sourceFingerprint,
           let encoded = try? JSONEncoder().encode(measured) {
            try? cache.put(encoded, for: key, generation: snapshot?.generation)
        }

        return Result(
            url: standardized,
            profile: measured,
            selectedTrack: trackInfo,
            availableTracks: selection.allTracks,
            sourceRevision: sourceRevision,
            snapshotToken: snapshotToken,
            cacheHit: false
        )
    }

    // MARK: - Private helpers

    private static func isIdentityTimeMap(_ timeMap: TimelineTimeMap) -> Bool {
        guard timeMap.conformedFrameRate == nil,
              timeMap.transitions.isEmpty,
              timeMap.segments.count == 1,
              let only = timeMap.segments.first,
              only.kind == .clip,
              only.ramp == nil,
              only.audioMode == .keepPitch,
              only.gainDB == 0,
              only.startTime == .zero,
              only.sourceStartTime == .zero,
              only.endTime == timeMap.sourceDuration,
              only.sourceEndTime == timeMap.sourceDuration else {
            return false
        }
        if let rate = only.rationalRate, !rate.isUnit {
            return false
        }
        return true
    }

    /// The transitions on the cuts `TimelineEdits.asset(from:)` makes and the shots' volumes, as the export resolves them.
    private static func resolvedCuts(
        of timeline: TimelineEdits,
        in original: AVURLAsset
    ) async throws -> (transitions: [ResolvedTransitionSpan], levels: ShotLevels) {
        guard timeline.hasTransitions || timeline.changesShotLevels,
              let video = try await original.loadTracks(withMediaType: .video).first else { return ([], .none) }
        let duration = try await original.load(.duration)
        let segments = try await timeline.snappedSegments(sourceDuration: duration, track: video)
        return (timeline.resolvedTransitions(segments: segments, sourceDuration: duration), ShotLevels(segments: segments))
    }

    private static func resolveCompositionAudioTrack(
        in composition: AVAsset,
        original: AVAsset,
        selectedTrackID: CMPersistentTrackID
    ) async throws -> AVAssetTrack {
        let compAudioTracks = try await composition.loadTracks(withMediaType: .audio)
        for compTrack in compAudioTracks {
            try Task.checkCancellation()
            let segments = try await compTrack.load(.segments)
            let referencesSelected = segments.contains { segment in
                guard !segment.isEmpty,
                      let compositionSegment = segment as? AVCompositionTrackSegment else {
                    return false
                }
                return compositionSegment.sourceTrackID == selectedTrackID
            }
            if referencesSelected {
                return compTrack
            }
        }

        // Fallback when all kept segments are gaps (every composition track contains only empty segments):
        // TimelineEdits.asset(from:) creates composition audio tracks in original audio track order.
        let originalAudioTracks = try await original.loadTracks(withMediaType: .audio)
        if let index = originalAudioTracks.firstIndex(where: { $0.trackID == selectedTrackID }),
           compAudioTracks.indices.contains(index) {
            return compAudioTracks[index]
        }

        throw LuttyError.message("Selected audio track is missing from the edited composition.")
    }

    /// Canonical, UUID-independent cache key parameters capturing track ID and playback-relevant timeline structure.
    package struct CacheParameters: Encodable, Sendable {
        /// One replaced voice and the file it plays, so a take recorded again is measured again.
        package struct Take: Encodable, Sendable {
            let start: Double
            let end: Double
            let sourceStart: Double
            let gainDB: Double
            let file: SourceFingerprint?
        }

        package let trackID: CMPersistentTrackID
        package let canonicalSections: [TimelineEdits.CanonicalCacheSection]
        /// Nil, and so absent from the key, unless the clip's frame rate was changed.
        package let conformedFrameRate: FrameRate?
        /// Nil, and so absent from the key, unless a voice was replaced.
        package let takes: [Take]?

        package init(trackID: CMPersistentTrackID, timeline: TimelineEdits, voiceReplacements: [VoiceReplacement] = []) {
            self.trackID = trackID
            self.canonicalSections = timeline.canonicalCacheProjection
            self.conformedFrameRate = timeline.conformedFrameRate
            self.takes = voiceReplacements.isEmpty ? nil : voiceReplacements.map {
                Take(start: $0.start, end: $0.end, sourceStart: $0.sourceStart, gainDB: $0.gainDB,
                     file: SourceFingerprint($0.sourceURL))
            }
        }
    }

    /// Canonical, UUID-independent cache key parameters capturing track ID and every playback-relevant
    /// detail of a `TimelineTimeMap` (cuts, speeds, ramps, holds, gaps, shot volumes, and audio transitions).
    package struct TimeMapCacheParameters: Encodable, Sendable {
        package struct CanonicalSegment: Encodable, Sendable {
            package let kind: String
            package let startValue: Int64
            package let startTimeScale: Int32
            package let endValue: Int64
            package let endTimeScale: Int32
            package let sourceStartValue: Int64
            package let sourceStartTimeScale: Int32
            package let sourceEndValue: Int64
            package let sourceEndTimeScale: Int32
            package let rateNumerator: Int32?
            package let rateDenominator: Int32?
            package let ramp: SpeedRamp?
            package let audioMode: SegmentAudioSpeedMode?
            package let gainDB: Double?

            package init(_ segment: TimelineSegment) {
                switch segment.kind {
                case .clip: self.kind = "clip"
                case .freeze: self.kind = "freeze"
                case .gap: self.kind = "gap"
                }
                self.startValue = segment.startTime.value
                self.startTimeScale = segment.startTime.timescale
                self.endValue = segment.endTime.value
                self.endTimeScale = segment.endTime.timescale
                self.sourceStartValue = segment.sourceStartTime.value
                self.sourceStartTimeScale = segment.sourceStartTime.timescale
                self.sourceEndValue = segment.sourceEndTime.value
                self.sourceEndTimeScale = segment.sourceEndTime.timescale
                self.rateNumerator = segment.rationalRate?.numerator
                self.rateDenominator = segment.rationalRate?.denominator
                self.ramp = segment.ramp
                self.audioMode = segment.audioMode == .keepPitch ? nil : segment.audioMode
                self.gainDB = segment.gainDB == 0 ? nil : segment.gainDB
            }
        }

        package struct CanonicalTransition: Encodable, Sendable {
            package let joinValue: Int64
            package let joinTimeScale: Int32
            package let effectiveDuration: Double
            package let effectiveAudioCrossfade: Double
            package let effectiveAudioSplitOffset: Double

            package init(_ span: ResolvedTransitionSpan) {
                self.joinValue = span.joinTime.value
                self.joinTimeScale = span.joinTime.timescale
                self.effectiveDuration = span.effectiveDuration
                self.effectiveAudioCrossfade = span.effectiveAudioCrossfade
                self.effectiveAudioSplitOffset = span.effectiveAudioSplitOffset
            }
        }

        package let trackID: CMPersistentTrackID
        package let sourceDurationValue: Int64
        package let sourceDurationTimeScale: Int32
        package let conformedFrameRate: FrameRate?
        package let segments: [CanonicalSegment]
        package let transitions: [CanonicalTransition]

        package init(trackID: CMPersistentTrackID, timeMap: TimelineTimeMap) {
            self.trackID = trackID
            self.sourceDurationValue = timeMap.sourceDuration.value
            self.sourceDurationTimeScale = timeMap.sourceDuration.timescale
            self.conformedFrameRate = timeMap.conformedFrameRate
            self.segments = timeMap.segments.map(CanonicalSegment.init)
            self.transitions = timeMap.transitions.map(CanonicalTransition.init)
        }
    }
}
