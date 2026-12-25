import Foundation

/// Replaces the sound of one passage on a clip's edited timeline with a recorded take or chosen audio file.
///
/// The range keeps its length: a shorter take leaves the remainder of the range silent, and a longer take is
/// trimmed at `end`. Short equal-power fades smooth both joins so there is no click.
public struct VoiceReplacement: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let gainRange = -24.0...12.0
    /// Fixed short equal-power crossfade duration at both joins, in seconds.
    public static let joinFadeSeconds = 0.015
    /// Shortest passage allowed, in seconds.
    public static let minimumDurationSeconds = 0.05
    /// Differences smaller than this are treated as matching the range length.
    public static let fitToleranceSeconds = 0.05

    public var id: UUID
    /// Start of the replaced passage on the clip's edited timeline, in seconds.
    public var start: Double
    /// End of the replaced passage on the clip's edited timeline, in seconds.
    public var end: Double
    /// Normalised absolute path to the replacement audio file.
    public var sourcePath: String
    /// Start offset inside the replacement audio file, in seconds.
    public var sourceStart: Double
    /// Manual gain applied to the replacement audio, in decibels.
    public var gainDB: Double

    public init(
        id: UUID = UUID(),
        start: Double,
        end: Double,
        sourcePath: String,
        sourceStart: Double = 0,
        gainDB: Double = 0
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.sourcePath = sourcePath
        self.sourceStart = sourceStart
        self.gainDB = gainDB
    }

    public var duration: Double { max(0, end - start) }

    public var sourceURL: URL { URL(fileURLWithPath: sourcePath) }

    public var sourceFileName: String { sourceURL.lastPathComponent }

    public var isValid: Bool {
        start.isFinite && end.isFinite && start >= 0 && end - start >= Self.minimumDurationSeconds
            && !sourcePath.isEmpty
            && sourceStart.isFinite && sourceStart >= 0
            && gainDB.isFinite && Self.gainRange.contains(gainDB)
    }

    /// How a take's available audio length compares with the passage it replaces.
    public enum Fit: Equatable, Sendable {
        case exact
        case shorter(silenceSeconds: Double)
        case longer(trimmedSeconds: Double)

        /// Signed difference (`available - range`): negative when shorter, positive when longer.
        public var differenceSeconds: Double {
            switch self {
            case .exact: 0
            case .shorter(let silence): -silence
            case .longer(let trimmed): trimmed
            }
        }

        /// Plain-language warning shown before Keep when the take does not match the range length.
        public var notice: String? {
            switch self {
            case .exact:
                return nil
            case .shorter(let silence):
                let text = Self.formatSeconds(silence)
                return "This take is \(text) shorter than the selected range. The rest of the range will be silent."
            case .longer(let trimmed):
                let text = Self.formatSeconds(trimmed)
                return "This take is \(text) longer than the selected range. The extra end will be trimmed."
            }
        }

        public static func evaluate(takeDuration: Double, sourceStart: Double = 0, rangeDuration: Double) -> Fit {
            let available = max(0, takeDuration - max(0, sourceStart))
            let target = max(0, rangeDuration)
            let diff = available - target
            if diff < -VoiceReplacement.fitToleranceSeconds {
                return .shorter(silenceSeconds: -diff)
            }
            if diff > VoiceReplacement.fitToleranceSeconds {
                return .longer(trimmedSeconds: diff)
            }
            return .exact
        }

        public static func formatSeconds(_ seconds: Double) -> String {
            let clamped = max(0, seconds)
            return clamped.formatted(.number.precision(.fractionLength(1))) + " s"
        }
    }

    public func fit(takeDuration: Double) -> Fit {
        Fit.evaluate(takeDuration: takeDuration, sourceStart: sourceStart, rangeDuration: duration)
    }
}

public extension Array where Element == VoiceReplacement {
    func movingReferences(_ newPath: (String) -> String?) -> [VoiceReplacement] {
        map {
            guard let moved = newPath($0.sourcePath) else { return $0 }
            var copy = $0
            copy.sourcePath = moved
            return copy
        }
    }
}

public extension AudioEdits {
    var hasVoiceReplacements: Bool { !voiceReplacements.isEmpty }

    /// The replaced voices to measure: none once the clip's sound is removed, when their files no longer matter.
    var measuredVoiceReplacements: [VoiceReplacement] { removed ? [] : voiceReplacements }

    /// Inserts or updates `replacement`, clearing any existing replacement with the same ID or overlapping range.
    mutating func setVoiceReplacement(_ replacement: VoiceReplacement) {
        voiceReplacements.removeAll { existing in
            existing.id == replacement.id || (existing.start < replacement.end && replacement.start < existing.end)
        }
        voiceReplacements.append(replacement)
        voiceReplacements.sort { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }
    }

    @discardableResult
    mutating func removeVoiceReplacement(id: UUID) -> Bool {
        let before = voiceReplacements.count
        voiceReplacements.removeAll { $0.id == id }
        return voiceReplacements.count != before
    }

    @discardableResult
    mutating func removeVoiceReplacements(overlapping start: Double, end: Double) -> Int {
        let before = voiceReplacements.count
        voiceReplacements.removeAll { $0.start < end && start < $0.end }
        return before - voiceReplacements.count
    }

    mutating func clearVoiceReplacements() {
        voiceReplacements.removeAll()
    }
}
