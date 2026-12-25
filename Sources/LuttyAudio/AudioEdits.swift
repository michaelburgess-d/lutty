import Foundation

public struct AudioEdits: Codable, Equatable, Sendable {
    public enum VoiceMode: String, CaseIterable, Identifiable, Codable, Sendable {
        case off, isolate, reduce

        public var id: Self { self }
        public var title: String {
            switch self {
            case .off: "Off"
            case .isolate: "Isolate Voice"
            case .reduce: "Reduce Voice"
            }
        }
    }

    /// Integrated loudness targets for Normalize Loudness (ITU-R BS.1770-4 / EBU R 128 gating).
    /// Every target limits to −1 dBTP; export lowers the ceiling to −2 dBTP for low-rate AAC.
    public enum LoudnessTarget: String, CaseIterable, Identifiable, Codable, Sendable {
        case social, podcast, broadcast

        public var id: Self { self }
        public var lufs: Double {
            switch self {
            case .social: -14
            case .podcast: -16
            case .broadcast: -23
            }
        }

        public var title: String {
            switch self {
            case .social: "Social"
            case .podcast: "Podcast"
            case .broadcast: "Broadcast"
            }
        }

        public var detail: String {
            switch self {
            case .social: "−14 LUFS for YouTube, Instagram and WhatsApp."
            case .podcast: "−16 LUFS for podcasts and spoken word."
            case .broadcast: "−23 LUFS for EBU R 128 broadcast delivery."
            }
        }
    }

    /// A loudness target as stored and recorded: Automatic follows the export preset.
    public enum LoudnessTargetSetting: String, CaseIterable, Identifiable, Codable, Sendable {
        case automatic, social, podcast, broadcast

        public var id: Self { self }

        public init(_ target: LoudnessTarget?) {
            self = switch target {
            case nil: .automatic
            case .social: .social
            case .podcast: .podcast
            case .broadcast: .broadcast
            }
        }

        public var target: LoudnessTarget? {
            switch self {
            case .automatic: nil
            case .social: .social
            case .podcast: .podcast
            case .broadcast: .broadcast
            }
        }
    }

    public static let gainRange = -24.0...12.0
    public static let eqRange = -12.0...12.0
    public static let noiseRange = 0.0...1.0
    public static let highPassRangeHz = 20.0...200.0
    /// Default cutoff in Hz when the user enables Reduce Rumble (`UX-074`).
    public static let defaultHighPassHz = 80.0

    public var muted = false
    public var removed = false
    public var leftMuted = false
    public var rightMuted = false
    public var normalizeLoudness = false
    public var gainDB = 0.0
    public var bassDB = 0.0
    public var midDB = 0.0
    public var trebleDB = 0.0
    public var noiseReduction = 0.0
    public var voiceMode: VoiceMode = .off
    public var lowMidDB: Double?
    public var highMidDB: Double?
    public var leftEQ: ChannelEQ?
    public var rightEQ: ChannelEQ?
    /// Optional rumble high-pass cutoff in Hz (`highPassRangeHz`), or `nil` when inactive.
    public var highPassHz: Double?
    /// Optional origin EQ preset raw identifier (`UX-072`), set when applying a preset, preserved across
    /// band edits, and cleared by Flat or Reset Equaliser.
    public var eqPresetID: String?
    /// An explicit target, or nil for Automatic: Social for YouTube, Instagram and WhatsApp exports,
    /// Podcast elsewhere. Settings saved before Automatic existed decode with an explicit Podcast target.
    public var loudnessTarget: LoudnessTarget?
    /// Replaced voice passages on the clip's edited timeline, ordered by start time.
    public var voiceReplacements: [VoiceReplacement] = []

    public init() {}

    /// The target used where no export preset applies. Automatic resolves to Podcast.
    public var resolvedLoudnessTarget: LoudnessTarget { loudnessTarget ?? .podcast }

    /// A copy whose Automatic target is resolved to `fallback`, the delivery's default.
    public func resolvingLoudnessTarget(_ fallback: LoudnessTarget) -> Self {
        var copy = self
        if copy.loudnessTarget == nil { copy.loudnessTarget = fallback }
        return copy
    }

    public var isNeutral: Bool { canonical == Self() }

    /// True when any DSP adjustment (gain, EQ, denoise, voice isolation, loudness, or mute) is active.
    /// Voice replacements are mixed before the DSP chain and do not switch on processing or limiting for the clip.
    public var hasProcessorEdits: Bool {
        var copy = canonical
        copy.voiceReplacements = []
        return copy != Self()
    }

    public var hasTrackAdjustments: Bool {
        removed || muted || leftMuted || rightMuted
    }

    public mutating func resetTrack() {
        removed = false
        muted = false
        leftMuted = false
        rightMuted = false
    }

    public var hasEQAdjustments: Bool {
        bassDB != 0 || midDB != 0 || trebleDB != 0
            || (lowMidDB ?? 0) != 0 || (highMidDB ?? 0) != 0
            || leftEQ != nil || rightEQ != nil
    }

    public mutating func resetEqualizer() {
        bassDB = 0
        midDB = 0
        trebleDB = 0
        lowMidDB = nil
        highMidDB = nil
        leftEQ = nil
        rightEQ = nil
        eqPresetID = nil
    }

    public var hasLevelAdjustments: Bool {
        gainDB != 0 || normalizeLoudness || loudnessTarget != nil
    }

    public mutating func resetLevel() {
        gainDB = 0
        normalizeLoudness = false
        loudnessTarget = nil
    }

    public var hasCleanupAdjustments: Bool {
        noiseReduction != 0 || voiceMode != .off || highPassHz != nil
    }

    /// Clearer Speech, for a clip of someone talking: an even level, the voice kept and the background taken away,
    /// and a tone that lifts words. Everything else stays: the gain, target, mutes, fades, Denoise and rumble filter.
    public mutating func applyClearerSpeech() {
        normalizeLoudness = true
        voiceMode = .isolate
        AudioEQPreset.podcast.apply(to: &self, channel: .both)
    }

    /// Whether everything Clearer Speech sets is still set.
    public var hasClearerSpeech: Bool {
        normalizeLoudness && voiceMode == .isolate && AudioEQPreset.podcast.matches(self, channel: .both)
    }

    public mutating func resetCleanup() {
        noiseReduction = 0
        voiceMode = .off
        highPassHz = nil
    }

    /// Equivalent settings compare equal here: a target has no effect while Normalize Loudness is off,
    /// and EQ provenance has no effect while all bands are flat.
    package var canonical: Self {
        var copy = self
        if !copy.normalizeLoudness { copy.loudnessTarget = nil }
        if !copy.hasEQAdjustments { copy.eqPresetID = nil }
        return copy
    }

    public var isValid: Bool {
        Self.gainRange.contains(gainDB) && Self.noiseRange.contains(noiseReduction) &&
            EQBand.allCases.allSatisfy { band in
                EQChannel.allCases.allSatisfy { Self.eqRange.contains(eqGain(for: band, channel: $0)) }
            } &&
            (highPassHz.map { $0.isFinite && Self.highPassRangeHz.contains($0) } ?? true) &&
            voiceReplacements.allSatisfy(\.isValid)
    }

    package var silencesTrack: Bool { muted || removed || (leftMuted && rightMuted) }

    package var loudnessSource: Self {
        var source = Self()
        source.leftMuted = leftMuted
        source.rightMuted = rightMuted
        source.bassDB = bassDB
        source.lowMidDB = lowMidDB
        source.midDB = midDB
        source.highMidDB = highMidDB
        source.trebleDB = trebleDB
        source.leftEQ = leftEQ
        source.rightEQ = rightEQ
        source.highPassHz = highPassHz
        source.noiseReduction = noiseReduction
        source.voiceMode = voiceMode
        source.voiceReplacements = voiceReplacements
        // The analysis gain depends on the target, so a target change needs a new analysis.
        source.loudnessTarget = resolvedLoudnessTarget
        return source
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case muted, removed, leftMuted, rightMuted, normalizeLoudness, gainDB, bassDB, midDB, trebleDB
        case noiseReduction, voiceMode, lowMidDB, highMidDB, leftEQ, rightEQ, highPassHz, eqPresetID, loudnessTarget
        case voiceReplacements
    }

    /// Version 2 writes `"loudnessTarget": "automatic"` for Normalize Loudness with no explicit target.
    /// Version 1 stored the default Podcast target as an absent key, so a normalized setting without
    /// the key migrates to an explicit Podcast target and keeps its −16 LUFS loudness.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try container.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        muted = try value(.muted, false)
        removed = try value(.removed, false)
        leftMuted = try value(.leftMuted, false)
        rightMuted = try value(.rightMuted, false)
        normalizeLoudness = try value(.normalizeLoudness, false)
        gainDB = try value(.gainDB, 0.0)
        bassDB = try value(.bassDB, 0.0)
        midDB = try value(.midDB, 0.0)
        trebleDB = try value(.trebleDB, 0.0)
        noiseReduction = try value(.noiseReduction, 0.0)
        voiceMode = try value(.voiceMode, VoiceMode.off)
        lowMidDB = try container.decodeIfPresent(Double.self, forKey: .lowMidDB)
        highMidDB = try container.decodeIfPresent(Double.self, forKey: .highMidDB)
        leftEQ = try container.decodeIfPresent(ChannelEQ.self, forKey: .leftEQ)
        rightEQ = try container.decodeIfPresent(ChannelEQ.self, forKey: .rightEQ)
        highPassHz = try container.decodeIfPresent(Double.self, forKey: .highPassHz)
        eqPresetID = try container.decodeIfPresent(String.self, forKey: .eqPresetID)
        if container.contains(.loudnessTarget) {
            let setting = try container.decodeIfPresent(LoudnessTargetSetting.self, forKey: .loudnessTarget)
            loudnessTarget = setting?.target
        } else {
            loudnessTarget = normalizeLoudness ? .podcast : nil
        }
        voiceReplacements = try value(.voiceReplacements, [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(muted, forKey: .muted)
        try container.encode(removed, forKey: .removed)
        try container.encode(leftMuted, forKey: .leftMuted)
        try container.encode(rightMuted, forKey: .rightMuted)
        try container.encode(normalizeLoudness, forKey: .normalizeLoudness)
        try container.encode(gainDB, forKey: .gainDB)
        try container.encode(bassDB, forKey: .bassDB)
        try container.encode(midDB, forKey: .midDB)
        try container.encode(trebleDB, forKey: .trebleDB)
        try container.encode(noiseReduction, forKey: .noiseReduction)
        try container.encode(voiceMode, forKey: .voiceMode)
        try container.encodeIfPresent(lowMidDB, forKey: .lowMidDB)
        try container.encodeIfPresent(highMidDB, forKey: .highMidDB)
        try container.encodeIfPresent(leftEQ, forKey: .leftEQ)
        try container.encodeIfPresent(rightEQ, forKey: .rightEQ)
        try container.encodeIfPresent(highPassHz, forKey: .highPassHz)
        try container.encodeIfPresent(eqPresetID, forKey: .eqPresetID)
        if loudnessTarget != nil || normalizeLoudness {
            try container.encode(LoudnessTargetSetting(loudnessTarget), forKey: .loudnessTarget)
        }
        if !voiceReplacements.isEmpty {
            try container.encode(voiceReplacements, forKey: .voiceReplacements)
        }
    }

    /// Store only the knobs a recorded step changes, so replay retains other audio settings.
    package struct Change: Codable, Sendable {
        package var muted: Bool?
        package var removed: Bool?
        package var leftMuted: Bool?
        package var rightMuted: Bool?
        package var normalizeLoudness: Bool?
        package var gainDB: Double?
        package var bassDB: Double?
        package var midDB: Double?
        package var trebleDB: Double?
        package var lowMidDB: Double?
        package var highMidDB: Double?
        package var leftEQ: ChannelEQChange?
        package var rightEQ: ChannelEQChange?
        package var highPassHz: Double?
        package var eqPresetID: String?
        package var noiseReduction: Double?
        package var voiceMode: VoiceMode?
        /// Steps recorded before Automatic existed hold an explicit target, including Podcast.
        package var loudnessTarget: LoudnessTargetSetting?

        package var isEmpty: Bool {
            muted == nil && removed == nil && leftMuted == nil && rightMuted == nil && normalizeLoudness == nil &&
                gainDB == nil && bassDB == nil && midDB == nil && trebleDB == nil && lowMidDB == nil && highMidDB == nil &&
                leftEQ == nil && rightEQ == nil && highPassHz == nil && eqPresetID == nil && noiseReduction == nil &&
                voiceMode == nil && loudnessTarget == nil
        }

        package init?(before: AudioEdits, after: AudioEdits) {
            guard before != after else { return nil }
            func changed<Value: Equatable>(_ path: KeyPath<AudioEdits, Value>) -> Value? {
                before[keyPath: path] == after[keyPath: path] ? nil : after[keyPath: path]
            }
            muted = changed(\.muted)
            removed = changed(\.removed)
            leftMuted = changed(\.leftMuted)
            rightMuted = changed(\.rightMuted)
            normalizeLoudness = changed(\.normalizeLoudness)
            gainDB = changed(\.gainDB)
            bassDB = changed(\.bassDB)
            midDB = changed(\.midDB)
            trebleDB = changed(\.trebleDB)
            lowMidDB = before.lowMidDB == after.lowMidDB ? nil : after.lowMidDB ?? 0
            highMidDB = before.highMidDB == after.highMidDB ? nil : after.highMidDB ?? 0
            leftEQ = ChannelEQChange(before: before.leftEQ, after: after.leftEQ)
            rightEQ = ChannelEQChange(before: before.rightEQ, after: after.rightEQ)
            highPassHz = before.highPassHz == after.highPassHz ? nil : after.highPassHz ?? 0
            eqPresetID = before.eqPresetID == after.eqPresetID ? nil : (after.eqPresetID ?? "")
            noiseReduction = changed(\.noiseReduction)
            voiceMode = changed(\.voiceMode)
            loudnessTarget = before.loudnessTarget == after.loudnessTarget ? nil : LoudnessTargetSetting(after.loudnessTarget)
            if isEmpty { return nil }
        }

        package func apply(to audio: inout AudioEdits) {
            if let muted { audio.muted = muted }
            if let removed { audio.removed = removed }
            if let leftMuted { audio.leftMuted = leftMuted }
            if let rightMuted { audio.rightMuted = rightMuted }
            if let normalizeLoudness { audio.normalizeLoudness = normalizeLoudness }
            if let gainDB { audio.gainDB = gainDB }
            if let bassDB { audio.bassDB = bassDB }
            if let midDB { audio.midDB = midDB }
            if let trebleDB { audio.trebleDB = trebleDB }
            if let lowMidDB { audio.lowMidDB = lowMidDB == 0 ? nil : lowMidDB }
            if let highMidDB { audio.highMidDB = highMidDB == 0 ? nil : highMidDB }
            leftEQ?.apply(to: &audio.leftEQ)
            rightEQ?.apply(to: &audio.rightEQ)
            if let highPassHz { audio.highPassHz = highPassHz == 0 ? nil : highPassHz }
            if let eqPresetID { audio.eqPresetID = eqPresetID.isEmpty ? nil : eqPresetID }
            if let noiseReduction { audio.noiseReduction = noiseReduction }
            if let voiceMode { audio.voiceMode = voiceMode }
            if let loudnessTarget { audio.loudnessTarget = loudnessTarget.target }
        }
    }
}
