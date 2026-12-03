public enum AudioEQPreset: String, CaseIterable, Identifiable, Sendable {
    case flat, treble, bass, w, v, voice, jazz, rock, classical, pop, acoustic, podcast

    public var id: Self { self }

    public var title: String {
        switch self {
        case .v, .w: rawValue.uppercased()
        case .voice: "Voice Boost"
        default: rawValue.capitalized
        }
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
        }
    }

    public func apply(to edits: inout AudioEdits, channel: AudioEdits.EQChannel) {
        for (band, gain) in zip(AudioEdits.EQBand.allCases, gains) {
            edits.setEQGain(gain, for: band, channel: channel)
        }
    }

    public func matches(_ edits: AudioEdits, channel: AudioEdits.EQChannel) -> Bool {
        let channels: [AudioEdits.EQChannel] = channel == .both ? [.left, .right] : [channel]
        return zip(AudioEdits.EQBand.allCases, gains).allSatisfy { band, gain in
            channels.allSatisfy { edits.eqGain(for: band, channel: $0) == gain }
        }
    }
}
