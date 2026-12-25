@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
import LuttyAudio
import LuttyFoundation

/// Measures speech-only loudness and true peak per shot on a clip's original (unlevelled) audio
/// and suggests conservative per-shot volumes (`Section.gainDB`) so speaking shots sit at a
/// consistent level without touching non-speech shots, Silent shots, freezes, gaps, or Normalise Loudness.
public enum DialogueLevelling {
    /// Default maximum upward boost per shot in dB.
    public static let defaultMaxBoostDB = 9.0
    /// Default maximum downward cut per shot in dB.
    public static let defaultMaxCutDB = 9.0
    /// Default minimum change in dB worth applying; smaller differences are left alone.
    public static let defaultDeadbandDB = 1.0
    /// Default true-peak ceiling in dBTP (`AudioTruePeak.defaultCeilingDB`, −1.0 dBTP).
    public static let defaultTruePeakCeilingDB = AudioTruePeak.defaultCeilingDB
    /// Default speech loudness (LUFS) at or below which a shot is flagged as unusually quiet.
    public static let defaultQuietThresholdLUFS = -36.0
    /// Default drop below the clip's median speech loudness (dB) at or above which a shot is flagged as unusually quiet.
    public static let defaultQuietBelowTargetDB = 12.0
    /// Default original true peak (dBTP) at or above which a shot is flagged as already clipped.
    public static let defaultClippedThresholdDBTP = -0.3

    /// Upper boost bound shared with Match Audio and `TimelineEdits.shotVolumeRange` (+12 dB).
    public static let maxAllowedBoostDB = min(AudioMatch.defaultMaxBoostDB, TimelineEdits.shotVolumeRange.upperBound)
    /// Upper cut magnitude shared with Match Audio and `TimelineEdits.shotVolumeRange` (18 dB).
    public static let maxAllowedCutDB = min(-AudioMatch.minGainDB, -TimelineEdits.shotVolumeRange.lowerBound)

    public enum ShotKind: String, Codable, Equatable, Sendable {
        case clip, freeze, gap
    }

    public enum Flag: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
        case unusuallyQuiet
        case alreadyClipped
        case heldBackByGainLimit
        case heldBackByPeakLimit
    }

    public enum LeaveAloneReason: String, Codable, Equatable, Sendable {
        case noAudioTrack
        case freezeFrame
        case gap
        case mutedShot
        case silentAudio
        case noClearSpeech
        case singleSpeechShot
        case alreadyLevel
        case peakHeadroomLimit

        public var message: String {
            switch self {
            case .noAudioTrack: "No audio track."
            case .freezeFrame: "Freeze frame."
            case .gap: "Gap."
            case .mutedShot: "Shot is set to Silent."
            case .silentAudio: "No audible sound."
            case .noClearSpeech: "No clear speech."
            case .singleSpeechShot: "Only one shot has clear speech."
            case .alreadyLevel: "Already within 1 dB of target."
            case .peakHeadroomLimit: "Held back by true-peak headroom."
            }
        }
    }

    public struct EditedRange: Codable, Equatable, Sendable {
        public let start: Double
        public let end: Double

        public var duration: Double { max(0, end - start) }

        public init(start: Double, end: Double) {
            let cleanStart = start.isFinite ? max(0, start) : 0
            let cleanEnd = end.isFinite ? max(cleanStart, end) : cleanStart
            self.start = cleanStart
            self.end = cleanEnd
        }
    }

    public struct Options: Codable, Equatable, Sendable {
        public var maxBoostDB: Double
        public var maxCutDB: Double
        public var deadbandDB: Double
        public var truePeakCeilingDB: Double
        public var quietThresholdLUFS: Double
        public var quietBelowTargetDB: Double
        public var clippedThresholdDBTP: Double

        public init(
            maxBoostDB: Double = DialogueLevelling.defaultMaxBoostDB,
            maxCutDB: Double = DialogueLevelling.defaultMaxCutDB,
            deadbandDB: Double = DialogueLevelling.defaultDeadbandDB,
            truePeakCeilingDB: Double = DialogueLevelling.defaultTruePeakCeilingDB,
            quietThresholdLUFS: Double = DialogueLevelling.defaultQuietThresholdLUFS,
            quietBelowTargetDB: Double = DialogueLevelling.defaultQuietBelowTargetDB,
            clippedThresholdDBTP: Double = DialogueLevelling.defaultClippedThresholdDBTP
        ) {
            self.maxBoostDB = maxBoostDB
            self.maxCutDB = maxCutDB
            self.deadbandDB = deadbandDB
            self.truePeakCeilingDB = truePeakCeilingDB
            self.quietThresholdLUFS = quietThresholdLUFS
            self.quietBelowTargetDB = quietBelowTargetDB
            self.clippedThresholdDBTP = clippedThresholdDBTP
        }

        fileprivate var sanitized: SanitizedOptions {
            SanitizedOptions(
                maxBoostDB: Self.clamp(maxBoostDB, to: 0.0...DialogueLevelling.maxAllowedBoostDB,
                                       fallback: DialogueLevelling.defaultMaxBoostDB),
                maxCutDB: Self.clamp(maxCutDB, to: 0.0...DialogueLevelling.maxAllowedCutDB,
                                     fallback: DialogueLevelling.defaultMaxCutDB),
                deadbandDB: deadbandDB.isFinite ? max(0, deadbandDB) : DialogueLevelling.defaultDeadbandDB,
                truePeakCeilingDB: truePeakCeilingDB.isFinite ? truePeakCeilingDB : DialogueLevelling.defaultTruePeakCeilingDB,
                quietThresholdLUFS: quietThresholdLUFS.isFinite ? quietThresholdLUFS : DialogueLevelling.defaultQuietThresholdLUFS,
                quietBelowTargetDB: quietBelowTargetDB.isFinite ? max(0, quietBelowTargetDB) : DialogueLevelling.defaultQuietBelowTargetDB,
                clippedThresholdDBTP: clippedThresholdDBTP.isFinite ? clippedThresholdDBTP : DialogueLevelling.defaultClippedThresholdDBTP
            )
        }

        private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
            guard value.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, value))
        }
    }

    fileprivate struct SanitizedOptions {
        let maxBoostDB: Double
        let maxCutDB: Double
        let deadbandDB: Double
        let truePeakCeilingDB: Double
        let quietThresholdLUFS: Double
        let quietBelowTargetDB: Double
        let clippedThresholdDBTP: Double
    }

    /// Pre-decision acoustic measurement for one timeline segment on its original unlevelled sound.
    public struct ShotMeasurement: Codable, Equatable, Sendable {
        public let id: UUID
        public let index: Int
        public let kind: ShotKind
        public let audioMode: SegmentAudioSpeedMode
        public let editedRange: EditedRange
        /// Volume currently stored on the timeline for this shot, in dB.
        public let currentGainDB: Double
        /// Profile measured with all shot volumes at 0 dB, or `nil` when unmeasured (no audio, Silent, freeze, gap).
        public let profile: AudioMatchProfile?

        public init(
            id: UUID = UUID(),
            index: Int,
            kind: ShotKind = .clip,
            audioMode: SegmentAudioSpeedMode = .keepPitch,
            editedRange: EditedRange,
            currentGainDB: Double = 0,
            profile: AudioMatchProfile?
        ) {
            self.id = id
            self.index = index
            self.kind = kind
            self.audioMode = audioMode
            self.editedRange = editedRange
            self.currentGainDB = DialogueLevelling.roundToTenth(currentGainDB)
            self.profile = profile
        }
    }

    /// Suggested volume and diagnostics for one timeline segment.
    public struct ShotResult: Codable, Equatable, Sendable {
        public let id: UUID
        public let index: Int
        public let kind: ShotKind
        public let editedRange: EditedRange
        public let hasClearSpeech: Bool
        public let speechFraction: Double
        /// Speech loudness (LUFS) heard with `currentGainDB`, or `nil` when the shot has no clear speech.
        public let speechLUFSBefore: Double?
        /// Speech loudness (LUFS) heard with `suggestedGainDB`, or `nil` when the shot has no clear speech.
        public let speechLUFSAfter: Double?
        /// True peak (dBTP) with `currentGainDB`, or `nil` when silent or without audio.
        public let truePeakBeforeDBTP: Double?
        /// True peak (dBTP) with `suggestedGainDB`, or `nil` when silent or without audio.
        public let truePeakAfterDBTP: Double?
        public let currentGainDB: Double
        public let suggestedGainDB: Double
        public let changed: Bool
        /// Present when `changed == false`, explaining why the shot's volume was left alone.
        public let leaveAloneReason: LeaveAloneReason?
        public let flags: [Flag]

        public var reasonMessage: String? { leaveAloneReason?.message }
    }

    /// Complete per-shot dialogue-levelling suggestion for a clip.
    public struct Result: Codable, Equatable, Sendable {
        public let targetSpeechLUFS: Double?
        public let truePeakCeilingDB: Double
        public let maxBoostDB: Double
        public let maxCutDB: Double
        public let deadbandDB: Double
        public let shots: [ShotResult]
        public let selectedTrack: AudioTrackSelection.TrackInfo?
        public let availableTracks: [AudioTrackSelection.TrackInfo]

        public var clipShotCount: Int { shots.count(where: { $0.kind == .clip }) }
        public var speechShotCount: Int { shots.count(where: \.hasClearSpeech) }
        public var changedCount: Int { shots.count(where: \.changed) }
        public var hasChanges: Bool { shots.contains(where: \.changed) }
        public var flaggedCount: Int { shots.count(where: { !$0.flags.isEmpty }) }

        /// One short plain-English summary line for the app status bar and CLI output.
        public var summaryMessage: String {
            let total = clipShotCount
            if total > 0, shots.filter({ $0.kind == .clip }).allSatisfy({ $0.leaveAloneReason == .noAudioTrack }) {
                return "This clip has no audio track."
            }
            if speechShotCount == 0 {
                return "No shots have clear speech. Nothing changed."
            }
            if speechShotCount == 1 {
                return "Only 1 shot has clear speech. Nothing to level."
            }
            let changed = changedCount
            if changed == 0 {
                let peakHeld = shots.count(where: { $0.leaveAloneReason == .peakHeadroomLimit })
                if peakHeld > 0 {
                    let noun = peakHeld == 1 ? "1 shot is" : "\(peakHeld) shots are"
                    return "No shots changed. \(noun) at the true-peak limit."
                }
                return "Dialogue is already level. Nothing changed."
            }
            let shotWord = total == 1 ? "shot" : "shots"
            var message = "Levelled \(changed) of \(total) \(shotWord)."
            let noSpeech = shots.count(where: {
                $0.kind == .clip && !$0.hasClearSpeech
                    && ($0.leaveAloneReason == .noClearSpeech || $0.leaveAloneReason == .silentAudio)
            })
            let muted = shots.count(where: { $0.leaveAloneReason == .mutedShot })
            let heldByPeak = shots.count(where: { $0.flags.contains(.heldBackByPeakLimit) })
            let heldByGain = shots.count(where: { $0.flags.contains(.heldBackByGainLimit) })
            if noSpeech > 0 {
                let verb = noSpeech == 1 ? "has" : "have"
                message += " \(noSpeech) \(verb) no clear speech."
            } else if muted > 0 {
                let verb = muted == 1 ? "is" : "are"
                message += " \(muted) \(verb) Silent."
            } else if heldByPeak > 0 {
                message += " \(heldByPeak) held back by peak headroom."
            } else if heldByGain > 0 {
                message += " \(heldByGain) held back by the gain limit."
            }
            return message
        }

        /// Writes each changed shot's suggested volume onto `timeline` using `setShotVolume`, leaving
        /// every other shot and all non-volume timeline edits untouched.
        @discardableResult
        public func apply(to timeline: inout TimelineEdits, sourceDuration: CMTime) -> Int {
            var applied = 0
            for shot in shots where shot.changed {
                if timeline.setShotVolume(segmentID: shot.id, gainDB: shot.suggestedGainDB, sourceDuration: sourceDuration) {
                    applied += 1
                }
            }
            return applied
        }
    }

    // MARK: - Pure solver

    /// Computes per-shot volume suggestions from pre-measured unlevelled shot profiles.
    ///
    /// - Target: median `speechLUFS` across shots with clear speech, so the clip's overall level barely moves.
    /// - Shots without clear speech, Silent shots, freezes and gaps are never changed.
    /// - Boosts and cuts stay within `[-maxCutDB, +maxBoostDB]` (default `±9 dB`) and boosts keep true-peak
    ///   headroom at or below `truePeakCeilingDB` (default `AudioTruePeak.defaultCeilingDB`, −1 dBTP) after rounding.
    /// - Differences smaller than `deadbandDB` (default `1 dB`) from the shot's current volume are ignored.
    /// - Running again after applying changes nothing.
    public static func suggest(
        shots: [ShotMeasurement],
        options: Options = Options(),
        selectedTrack: AudioTrackSelection.TrackInfo? = nil,
        availableTracks: [AudioTrackSelection.TrackInfo] = []
    ) -> Result {
        let config = options.sanitized

        let speechLevels: [Double] = shots.compactMap { shot in
            guard isEligibleSpeechShot(shot), let speechLUFS = shot.profile?.speechLUFS else { return nil }
            return speechLUFS
        }
        let targetSpeechLUFS = median(speechLevels)
        let canLevel = speechLevels.count >= 2

        let results: [ShotResult] = shots.map { shot in
            let current = roundToTenth(shot.currentGainDB)
            let profile = shot.profile
            let rawPeak = profile?.truePeakDBTP
            let isClipped = rawPeak.map { $0 >= config.clippedThresholdDBTP } ?? false

            func unchanged(
                hasClearSpeech: Bool,
                speechLUFS: Double?,
                reason: LeaveAloneReason,
                flags: [Flag]
            ) -> ShotResult {
                let heardSpeech = hasClearSpeech ? speechLUFS.map { $0 + current } : nil
                let heardPeak = rawPeak.map { $0 + current }
                return ShotResult(
                    id: shot.id,
                    index: shot.index,
                    kind: shot.kind,
                    editedRange: shot.editedRange,
                    hasClearSpeech: hasClearSpeech,
                    speechFraction: profile?.speechFraction ?? 0,
                    speechLUFSBefore: heardSpeech,
                    speechLUFSAfter: heardSpeech,
                    truePeakBeforeDBTP: heardPeak,
                    truePeakAfterDBTP: heardPeak,
                    currentGainDB: current,
                    suggestedGainDB: current,
                    changed: false,
                    leaveAloneReason: reason,
                    flags: flags
                )
            }

            switch shot.kind {
            case .freeze:
                return unchanged(hasClearSpeech: false, speechLUFS: nil, reason: .freezeFrame, flags: [])
            case .gap:
                return unchanged(hasClearSpeech: false, speechLUFS: nil, reason: .gap, flags: [])
            case .clip:
                break
            }

            if shot.audioMode == .mute {
                return unchanged(hasClearSpeech: false, speechLUFS: nil, reason: .mutedShot, flags: [])
            }
            guard let profile else {
                return unchanged(hasClearSpeech: false, speechLUFS: nil, reason: .noAudioTrack, flags: [])
            }
            if profile.isSilent || profile.clipClass == .silent {
                return unchanged(hasClearSpeech: false, speechLUFS: nil, reason: .silentAudio, flags: [])
            }
            guard isEligibleSpeechShot(shot), let rawSpeech = profile.speechLUFS else {
                let flags: [Flag] = isClipped ? [.alreadyClipped] : []
                return unchanged(hasClearSpeech: false, speechLUFS: nil, reason: .noClearSpeech, flags: flags)
            }

            if !canLevel {
                var flags: [Flag] = []
                if rawSpeech <= config.quietThresholdLUFS { flags.append(.unusuallyQuiet) }
                if isClipped { flags.append(.alreadyClipped) }
                return unchanged(hasClearSpeech: true, speechLUFS: rawSpeech, reason: .singleSpeechShot, flags: flags)
            }

            guard let target = targetSpeechLUFS else {
                return unchanged(hasClearSpeech: true, speechLUFS: rawSpeech, reason: .singleSpeechShot, flags: [])
            }

            let rawGain = target - rawSpeech
            var flags: [Flag] = []
            if rawSpeech <= config.quietThresholdLUFS || rawGain >= config.quietBelowTargetDB {
                flags.append(.unusuallyQuiet)
            }
            if isClipped {
                flags.append(.alreadyClipped)
            }

            let limitedGain = min(config.maxBoostDB, max(-config.maxCutDB, rawGain))
            if rawGain > config.maxBoostDB + 1e-6 || rawGain < -config.maxCutDB - 1e-6 {
                flags.append(.heldBackByGainLimit)
            }

            var hitPeakLimit = false
            let candidateGain: Double
            if limitedGain > 0, let peak = rawPeak {
                let maxPeakBoost = max(0.0, config.truePeakCeilingDB - peak)
                if limitedGain > maxPeakBoost + 1e-6 {
                    hitPeakLimit = true
                    flags.append(.heldBackByPeakLimit)
                    candidateGain = floorToTenth(maxPeakBoost)
                } else {
                    let rounded = roundToTenth(limitedGain)
                    if peak + rounded > config.truePeakCeilingDB + 1e-9 {
                        hitPeakLimit = true
                        flags.append(.heldBackByPeakLimit)
                        candidateGain = floorToTenth(maxPeakBoost)
                    } else {
                        candidateGain = rounded
                    }
                }
            } else {
                candidateGain = roundToTenth(limitedGain)
            }

            let delta = candidateGain - current
            // A small step down still counts when the shot's own volume pushes it over the peak ceiling.
            let relievesPeak = delta < 0 && rawPeak.map { $0 + current > config.truePeakCeilingDB + 1e-9 } ?? false
            if abs(delta) < 1e-9 || (abs(delta) < config.deadbandDB - 1e-9 && !relievesPeak) {
                let reason: LeaveAloneReason = hitPeakLimit ? .peakHeadroomLimit : .alreadyLevel
                return unchanged(hasClearSpeech: true, speechLUFS: rawSpeech, reason: reason, flags: flags)
            }

            return ShotResult(
                id: shot.id,
                index: shot.index,
                kind: shot.kind,
                editedRange: shot.editedRange,
                hasClearSpeech: true,
                speechFraction: profile.speechFraction,
                speechLUFSBefore: rawSpeech + current,
                speechLUFSAfter: rawSpeech + candidateGain,
                truePeakBeforeDBTP: rawPeak.map { $0 + current },
                truePeakAfterDBTP: rawPeak.map { $0 + candidateGain },
                currentGainDB: current,
                suggestedGainDB: candidateGain,
                changed: true,
                leaveAloneReason: nil,
                flags: flags
            )
        }

        return Result(
            targetSpeechLUFS: targetSpeechLUFS,
            truePeakCeilingDB: config.truePeakCeilingDB,
            maxBoostDB: config.maxBoostDB,
            maxCutDB: config.maxCutDB,
            deadbandDB: config.deadbandDB,
            shots: results,
            selectedTrack: selectedTrack,
            availableTracks: availableTracks
        )
    }

    // MARK: - Media measurement

    /// Measures each audible clip shot on the original unlevelled sound (`timeline.withoutShotVolumes`)
    /// using Match Audio's `AudioMatchEditedPCM` / `AudioMatchProfile` pipeline, then returns suggestions.
    /// A shot with a replaced voice is judged on the new words, which its volume also changes.
    public static func analyze(
        url: URL,
        timeline: TimelineEdits = TimelineEdits(),
        voiceReplacements: [VoiceReplacement] = [],
        preferredTrackID: CMPersistentTrackID? = nil,
        options: Options = Options(),
        onProgress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil
    ) async throws -> Result {
        try Task.checkCancellation()
        guard url.isFileURL else {
            throw LuttyError.message("Clip URL must be a local file URL.")
        }

        let standardized = url.mediaFile.standardizedFileURL
        var unlevelled = timeline.withoutShotVolumes
        unlevelled.rippleDelete = true

        let original = try await MediaFormats.prepareVideoAsset(
            standardized,
            preciseTiming: unlevelled.changesPlayback
        )
        let sourceDuration = try await original.load(.duration)
        let selection = try await AudioTrackSelection.select(
            in: original,
            preferredTrackID: preferredTrackID
        )

        let trackInfo: AudioTrackSelection.TrackInfo?
        let selectedTrack: AVAssetTrack?
        switch selection.decision {
        case .noAudio:
            trackInfo = nil
            selectedTrack = nil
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

        let segments: [TimelineSegment]
        if unlevelled.hasRetimeEdits {
            let frames = try await VideoFrameTimeline.load(from: standardized)
            segments = try await frames.retimedSegments(for: unlevelled)
        } else if let videoTrack = try await original.loadTracks(withMediaType: .video).first {
            segments = try await unlevelled.snappedSegments(sourceDuration: sourceDuration, track: videoTrack)
        } else {
            segments = unlevelled.segments(sourceDuration: sourceDuration)
        }

        guard let selectedTrack else {
            let unmeasured = segments.enumerated().map { index, segment in
                ShotMeasurement(
                    id: segment.id,
                    index: index,
                    kind: shotKind(of: segment.kind),
                    audioMode: segment.audioMode,
                    editedRange: EditedRange(start: segment.start, end: segment.end),
                    currentGainDB: segment.kind == .clip ? (timeline.shotVolume(segmentID: segment.id) ?? 0) : 0,
                    profile: nil
                )
            }
            return suggest(
                shots: unmeasured,
                options: options,
                selectedTrack: nil,
                availableTracks: selection.allTracks
            )
        }

        let totalAudible = segments.count(where: { $0.kind == .clip && $0.audioMode != .mute })
        onProgress?(0, totalAudible)

        var measurements: [ShotMeasurement] = []
        measurements.reserveCapacity(segments.count)
        var completed = 0

        if !unlevelled.changesPlayback {
            for (index, segment) in segments.enumerated() {
                try Task.checkCancellation()
                let profile: AudioMatchProfile?
                if segment.kind == .clip, segment.audioMode != .mute {
                    let range = clampedEditedRange(for: segment, within: sourceDuration)
                    profile = try await AudioMatchEditedPCM.measure(
                        asset: original,
                        track: selectedTrack,
                        transitions: [],
                        levels: .none,
                        voiceReplacements: voiceReplacements,
                        editedRange: range
                    )
                    completed += 1
                    onProgress?(completed, totalAudible)
                } else {
                    profile = nil
                }
                measurements.append(makeMeasurement(segment: segment, index: index, timeline: timeline, profile: profile))
            }
        } else if unlevelled.hasRetimeEdits {
            let (descriptions, trackRange) = try await selectedTrack.load(.formatDescriptions, .timeRange)
            guard let description = descriptions.first,
                  let delivery = AudioDeliveryFormat.preview(of: description) else {
                throw LuttyError.message("Selected audio track format is unavailable.")
            }
            let input = try RetimedAudioExportInput(
                asset: original,
                track: selectedTrack,
                segments: segments,
                trackRange: trackRange,
                sampleRate: delivery.sampleRate,
                transitions: [], // Each shot is judged on its own words, not a neighbour's across a J/L cut or crossfade.
                levels: .none
            )
            for (index, segment) in segments.enumerated() {
                try Task.checkCancellation()
                let profile: AudioMatchProfile?
                if segment.kind == .clip, segment.audioMode != .mute {
                    let range = clampedEditedRange(for: segment, within: input.duration)
                    profile = try await AudioMatchEditedPCM.measure(
                        retimed: input,
                        delivery: delivery,
                        voiceReplacements: voiceReplacements,
                        editedRange: range
                    )
                    completed += 1
                    onProgress?(completed, totalAudible)
                } else {
                    profile = nil
                }
                measurements.append(makeMeasurement(segment: segment, index: index, timeline: timeline, profile: profile))
            }
        } else {
            let composition = try await unlevelled.asset(from: original)
            let compDuration = try await composition.load(.duration)
            let matchedCompTrack = try await resolveCompositionAudioTrack(
                in: composition,
                original: original,
                selectedTrackID: selectedTrack.trackID
            )
            for (index, segment) in segments.enumerated() {
                try Task.checkCancellation()
                let profile: AudioMatchProfile?
                if segment.kind == .clip, segment.audioMode != .mute {
                    let range = clampedEditedRange(for: segment, within: compDuration)
                    profile = try await AudioMatchEditedPCM.measure(
                        asset: composition,
                        track: matchedCompTrack,
                        transitions: [],
                        levels: .none,
                        voiceReplacements: voiceReplacements,
                        editedRange: range
                    )
                    completed += 1
                    onProgress?(completed, totalAudible)
                } else {
                    profile = nil
                }
                measurements.append(makeMeasurement(segment: segment, index: index, timeline: timeline, profile: profile))
            }
        }

        return suggest(
            shots: measurements,
            options: options,
            selectedTrack: trackInfo,
            availableTracks: selection.allTracks
        )
    }

    // MARK: - Private helpers

    private static func isEligibleSpeechShot(_ shot: ShotMeasurement) -> Bool {
        guard shot.kind == .clip,
              shot.audioMode != .mute,
              let profile = shot.profile,
              !profile.isSilent,
              profile.clipClass == .speech,
              profile.speechLUFS != nil,
              profile.speechFraction >= AudioMatchProfile.speechClassificationThreshold else {
            return false
        }
        return true
    }

    private static func shotKind(of kind: TimelineSegment.Kind) -> ShotKind {
        switch kind {
        case .clip: .clip
        case .freeze: .freeze
        case .gap: .gap
        }
    }

    private static func makeMeasurement(
        segment: TimelineSegment,
        index: Int,
        timeline: TimelineEdits,
        profile: AudioMatchProfile?
    ) -> ShotMeasurement {
        ShotMeasurement(
            id: segment.id,
            index: index,
            kind: shotKind(of: segment.kind),
            audioMode: segment.audioMode,
            editedRange: EditedRange(start: segment.start, end: segment.end),
            currentGainDB: segment.kind == .clip ? (timeline.shotVolume(segmentID: segment.id) ?? 0) : 0,
            profile: profile
        )
    }

    private static func clampedEditedRange(for segment: TimelineSegment, within duration: CMTime) -> CMTimeRange {
        let start = min(max(.zero, segment.startTime), duration)
        let end = min(max(start, segment.endTime), duration)
        let span = TimelineTimeMath.offset(.zero, from: start, to: end)
        if TimelineTimeMath.isExactTime(span), span >= .zero {
            let checkEnd = TimelineTimeMath.add(start, span)
            if TimelineTimeMath.isExactTime(checkEnd), checkEnd <= duration {
                return CMTimeRange(start: start, duration: span)
            }
        }
        return CMTimeRange(start: start, end: end)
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
        let originalAudioTracks = try await original.loadTracks(withMediaType: .audio)
        if let index = originalAudioTracks.firstIndex(where: { $0.trackID == selectedTrackID }),
           compAudioTracks.indices.contains(index) {
            return compAudioTracks[index]
        }
        throw LuttyError.message("Selected audio track is missing from the edited composition.")
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    private static func roundToTenth(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = min(TimelineEdits.shotVolumeRange.upperBound, max(TimelineEdits.shotVolumeRange.lowerBound, value))
        let rounded = (clamped * 10.0).rounded() / 10.0
        return rounded == 0 ? 0 : rounded
    }

    private static func floorToTenth(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = min(TimelineEdits.shotVolumeRange.upperBound, max(TimelineEdits.shotVolumeRange.lowerBound, value))
        let floored = floor(clamped * 10.0 + 1e-9) / 10.0
        return floored == 0 ? 0 : floored
    }
}
