public enum AudioEQPreset: String, CaseIterable, Identifiable, Sendable {
    case flat, treble, bass, w, v, voice, jazz, rock, classical, pop, acoustic, podcast
    case lessBoomy = "lessboomy"

    public var id: Self { self }

    /// Front-row task presets surfaced at Level 1 of the Equaliser disclosure (`UX-072`).
    public static let taskPresets: [Self] = [.flat, .podcast, .lessBoomy, .treble]

    /// Additional curves kept one step away under **More Curves** (`UX-072`).
    public static let moreCurves: [Self] = [.voice, .bass, .jazz, .rock, .classical, .pop, .acoustic, .w, .v]

    /// Legacy/CLI display name (preserved for existing CLI output and summary compatibility).
    public var title: String {
        switch self {
        case .v, .w: rawValue.uppercased()
        case .voice: "Voice Boost"
        case .lessBoomy: "Less Boomy"
        default: rawValue.capitalized
        }
    }

    /// Task-first display name used in the Equaliser UI and collapsed header summaries (`UX-072`).
    public var taskTitle: String {
        switch self {
        case .flat: "Flat"
        case .podcast: "Speech Clearer"
        case .lessBoomy: "Less Boomy"
        case .treble: "Brighter"
        case .voice: "Speech Boost"
        case .bass: "Bass Boost"
        case .v, .w: rawValue.uppercased()
        default: rawValue.capitalized
        }
    }

    /// Distinct plain-language O-18 description of what this curve fixes (`UX-072`).
    public var tooltipDetail: String {
        switch self {
        case .flat: "Resets all frequency bands to 0 dB."
        case .podcast: "Lifts voices out of a muddy or boomy recording."
        case .lessBoomy: "Cuts the low rumble and boom that makes rooms and cars sound muddy."
        case .treble: "Adds crispness to dull or muffled recordings."
        case .voice: "Pushes vocals and dialogue forward in a busy mix."
        case .bass: "Adds weight and warmth to thin recordings."
        case .jazz: "Warm lows and crisp highs with relaxed mids."
        case .rock: "Punches up lows and highs for energetic music."
        case .classical: "Gentle warmth and airy highs for acoustic instruments."
        case .pop: "Lifts vocals and upper mids for a modern balance."
        case .acoustic: "Natural warmth and sparkle for guitars and live sound."
        case .w: "Boosts bass, mids and treble while trimming mud."
        case .v: "Scoops the mids and lifts both bass and treble."
        }
    }

    /// Parses a preset identifier case-insensitively, accepting `"lessBoomy"`, `"lessboomy"`, and `"less-boomy"`.
    public static func parse(_ raw: String) -> Self? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        return Self(rawValue: normalized)
    }

    /// Gains in the same low-to-high order as EQBand.allCases.
    public var gains: [Double] {
        switch self {
        case .flat: [0, 0, 0, 0, 0]
        case .treble: [0, 0, 0, 2, 5]
        case .bass: [5, 3, 0, 0, 0]
        case .w: [3, -2, 3, -2, 3]
        case .v: [4, 1, -3, 1, 4]
        case .voice: [-4, -2, 2, 4, 1]
        case .jazz: [3, 1, -1, 1, 3]
        case .rock: [4, 0, -2, 2, 4]
        case .classical: [2, 1, 0, 0, 3]
        case .pop: [-1, 1, 2, 3, 1]
        case .acoustic: [2, 0, 1, 2, 2]
        case .podcast: [-5, -2, 2, 3, -1]
        case .lessBoomy: [-6, -3, 0, 0, 0]
        }
    }

    public func apply(to edits: inout AudioEdits, channel: AudioEdits.EQChannel) {
        for (band, gain) in zip(AudioEdits.EQBand.allCases, gains) {
            edits.setEQGain(gain, for: band, channel: channel)
        }
        if self == .flat {
            if !edits.hasEQAdjustments {
                edits.eqPresetID = nil
            }
        } else if channel == .both {
            edits.eqPresetID = rawValue
        }
    }

    public func matches(_ edits: AudioEdits, channel: AudioEdits.EQChannel) -> Bool {
        let channels: [AudioEdits.EQChannel] = channel == .both ? [.left, .right] : [channel]
        return zip(AudioEdits.EQBand.allCases, gains).allSatisfy { band, gain in
            channels.allSatisfy { edits.eqGain(for: band, channel: $0) == gain }
        }
    }

    /// Derived EQ provenance state for headers and front-row tile outlines (`UX-070`, `UX-072`).
    public enum Provenance: Equatable, Sendable {
        case flat
        case exact(AudioEQPreset)
        case modified(origin: AudioEQPreset)
        case custom
    }

    /// Resolves whether `edits` is flat, matches a curve exactly, was modified from an origin preset,
    /// or is fully custom. Prefers persisted `edits.eqPresetID` and falls back to nearest-curve
    /// matching (within 2 dB total distance) for older recipes that omitted `eqPresetID`.
    public static func provenance(for edits: AudioEdits, channel: AudioEdits.EQChannel = .both) -> Provenance {
        if !edits.hasEQAdjustments || Self.flat.matches(edits, channel: channel) {
            return .flat
        }
        let origin = edits.eqPresetID.flatMap(Self.parse)
        let hasSplit = edits.leftEQ != nil || edits.rightEQ != nil

        if channel == .both {
            if !hasSplit {
                if let origin, origin != .flat, origin.matches(edits, channel: .both) {
                    return .exact(origin)
                }
                if let matched = allCases.first(where: { $0 != .flat && $0.matches(edits, channel: .both) }) {
                    return .exact(matched)
                }
            }
            if let origin, origin != .flat {
                return .modified(origin: origin)
            }
            if !hasSplit, let inferred = nearestCurve(for: edits) {
                return .modified(origin: inferred)
            }
            return .custom
        } else {
            if let origin, origin != .flat, origin.matches(edits, channel: channel) {
                return .exact(origin)
            }
            if let matched = allCases.first(where: { $0 != .flat && $0.matches(edits, channel: channel) }) {
                return .exact(matched)
            }
            if let origin, origin != .flat {
                return .modified(origin: origin)
            }
            return .custom
        }
    }

    private static func nearestCurve(for edits: AudioEdits) -> Self? {
        let current = AudioEdits.EQBand.allCases.map { edits.eqGain(for: $0, channel: .both) }
        func distance(_ a: [Double], _ b: [Double]) -> Double {
            zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) }
        }
        guard let nearest = allCases
            .filter({ $0 != .flat })
            .min(by: { distance(current, $0.gains) < distance(current, $1.gains) }) else {
            return nil
        }
        let nearestDist = distance(current, nearest.gains)
        let flatDist = distance(current, Self.flat.gains)
        guard nearestDist < flatDist, nearestDist <= 2.0 else { return nil }
        return nearest
    }
}
