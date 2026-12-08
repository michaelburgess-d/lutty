extension AudioEdits {
    public enum EQChannel: String, CaseIterable, Identifiable, Sendable {
        case both, left, right

        public var id: Self { self }
    }

    public enum EQBand: String, CaseIterable, Identifiable, Codable, Sendable {
        case bass, lowMid, mid, highMid, treble

        public var id: Self { self }

        public var title: String {
            switch self {
            case .bass: "Bass"
            case .lowMid: "Low Mid"
            case .mid: "Mid"
            case .highMid: "High Mid"
            case .treble: "Treble"
            }
        }

        public var frequencyHz: Double {
            switch self {
            case .bass: 180
            case .lowMid: 350
            case .mid: 1_250
            case .highMid: 2_800
            case .treble: 4_500
            }
        }

        public var settingsKey: String { rawValue + "DB" }

        fileprivate var bandGain: WritableKeyPath<ChannelEQ, Double?> {
            switch self {
            case .bass: \.bassDB
            case .lowMid: \.lowMidDB
            case .mid: \.midDB
            case .highMid: \.highMidDB
            case .treble: \.trebleDB
            }
        }
    }

    public struct ChannelEQ: Codable, Equatable, Sendable {
        public var bassDB: Double?
        public var lowMidDB: Double?
        public var midDB: Double?
        public var highMidDB: Double?
        public var trebleDB: Double?

        public init() {}

        fileprivate subscript(band: EQBand) -> Double? {
            get { self[keyPath: band.bandGain] }
            set { self[keyPath: band.bandGain] = newValue }
        }
    }

    /// Both reads the shared setting. Read Left and Right independently to show mixed values.
    public func eqGain(for band: EQBand, channel: EQChannel) -> Double {
        let shared: Double
        switch band {
        case .bass: shared = bassDB
        case .lowMid: shared = lowMidDB ?? 0
        case .mid: shared = midDB
        case .highMid: shared = highMidDB ?? 0
        case .treble: shared = trebleDB
        }
        switch channel {
        case .both: return shared
        case .left: return leftEQ?[band] ?? shared
        case .right: return rightEQ?[band] ?? shared
        }
    }

    public mutating func setEQGain(_ value: Double, for band: EQBand, channel: EQChannel) {
        switch channel {
        case .both:
            switch band {
            case .bass: bassDB = value
            case .lowMid: lowMidDB = value == 0 ? nil : value
            case .mid: midDB = value
            case .highMid: highMidDB = value == 0 ? nil : value
            case .treble: trebleDB = value
            }
            Self.setChannelGain(nil, for: band, in: &leftEQ)
            Self.setChannelGain(nil, for: band, in: &rightEQ)
        case .left:
            let gain = value == eqGain(for: band, channel: .both) ? nil : value
            Self.setChannelGain(gain, for: band, in: &leftEQ)
        case .right:
            let gain = value == eqGain(for: band, channel: .both) ? nil : value
            Self.setChannelGain(gain, for: band, in: &rightEQ)
        }
    }

    private static func setChannelGain(_ gain: Double?, for band: EQBand, in settings: inout ChannelEQ?) {
        var overrides = settings ?? ChannelEQ()
        overrides[band] = gain
        settings = overrides == ChannelEQ() ? nil : overrides
    }

    package struct ChannelEQChange: Codable, Sendable {
        private let gains: ChannelEQ
        private let sharedBands: [EQBand]

        package init?(before: ChannelEQ?, after: ChannelEQ?) {
            var changes = ChannelEQ()
            var cleared: [EQBand] = []
            for band in EQBand.allCases where before?[band] != after?[band] {
                if let gain = after?[band] { changes[band] = gain }
                else { cleared.append(band) }
            }
            guard changes != ChannelEQ() || !cleared.isEmpty else { return nil }
            gains = changes
            sharedBands = cleared
        }

        package func apply(to settings: inout ChannelEQ?) {
            for band in sharedBands { AudioEdits.setChannelGain(nil, for: band, in: &settings) }
            for band in EQBand.allCases {
                if let gain = gains[band] { AudioEdits.setChannelGain(gain, for: band, in: &settings) }
            }
        }
    }
}
