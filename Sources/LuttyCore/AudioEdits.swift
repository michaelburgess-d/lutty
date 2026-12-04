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

    public static let gainRange = -24.0...12.0
    public static let eqRange = -12.0...12.0
    public static let noiseRange = 0.0...1.0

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

    public init() {}

    public var isNeutral: Bool { self == Self() }

    public var isValid: Bool {
        Self.gainRange.contains(gainDB) && Self.noiseRange.contains(noiseReduction) &&
            EQBand.allCases.allSatisfy { band in
                EQChannel.allCases.allSatisfy { Self.eqRange.contains(eqGain(for: band, channel: $0)) }
            }
    }

    package var silencesTrack: Bool { muted || removed || (leftMuted && rightMuted) }

    var loudnessSource: Self {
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
        source.noiseReduction = noiseReduction
        source.voiceMode = voiceMode
        return source
    }

    /// Store only the knobs a recorded step changes, so replay retains other audio settings.
    struct Change: Codable, Sendable {
        var muted: Bool?
        var removed: Bool?
        var leftMuted: Bool?
        var rightMuted: Bool?
        var normalizeLoudness: Bool?
        var gainDB: Double?
        var bassDB: Double?
        var midDB: Double?
        var trebleDB: Double?
        var lowMidDB: Double?
        var highMidDB: Double?
        var leftEQ: ChannelEQChange?
        var rightEQ: ChannelEQChange?
        var noiseReduction: Double?
        var voiceMode: VoiceMode?

        var isEmpty: Bool {
            muted == nil && removed == nil && leftMuted == nil && rightMuted == nil && normalizeLoudness == nil &&
                gainDB == nil && bassDB == nil && midDB == nil && trebleDB == nil && lowMidDB == nil && highMidDB == nil &&
                leftEQ == nil && rightEQ == nil && noiseReduction == nil && voiceMode == nil
        }

        init?(before: AudioEdits, after: AudioEdits) {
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
            noiseReduction = changed(\.noiseReduction)
            voiceMode = changed(\.voiceMode)
        }

        func apply(to audio: inout AudioEdits) {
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
            if let noiseReduction { audio.noiseReduction = noiseReduction }
            if let voiceMode { audio.voiceMode = voiceMode }
        }
    }
}
