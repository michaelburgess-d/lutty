import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

package struct WorkflowCodingKey: CodingKey {
    package let stringValue: String
    package var intValue: Int? { nil }

    package init(stringValue: String) { self.stringValue = stringValue }
    package init?(intValue: Int) { nil }
}

package func rejectUnknownWorkflowKeys(
    in raw: KeyedDecodingContainer<WorkflowCodingKey>,
    allowed: Set<String>,
    context: String
) throws {
    if let unknown = raw.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
        throw DecodingError.dataCorrupted(.init(
            codingPath: raw.codingPath + [unknown],
            debugDescription: "Unknown \(context) field \(unknown.stringValue)."
        ))
    }
}

// MARK: - Comparison & Operator Types

public enum NumericComparison: Codable, Equatable, Sendable {
    case eq(Double)
    case ne(Double)
    case lt(Double)
    case lte(Double)
    case gt(Double)
    case gte(Double)
    case between(min: Double, max: Double)
    case within(target: Double, tolerance: Double)

    private enum Kind: String, Codable {
        case eq, ne, lt, lte, gt, gte, between, within
    }

    private enum CodingKeys: String, CodingKey {
        case kind, value, min, max, target, tolerance
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let allowed: Set<String> = switch kind {
        case .eq, .ne, .lt, .lte, .gt, .gte: ["kind", "value"]
        case .between: ["kind", "min", "max"]
        case .within: ["kind", "target", "tolerance"]
        }
        try rejectUnknownWorkflowKeys(in: raw, allowed: allowed, context: "numeric comparison")

        switch kind {
        case .eq: self = .eq(try container.decode(Double.self, forKey: .value))
        case .ne: self = .ne(try container.decode(Double.self, forKey: .value))
        case .lt: self = .lt(try container.decode(Double.self, forKey: .value))
        case .lte: self = .lte(try container.decode(Double.self, forKey: .value))
        case .gt: self = .gt(try container.decode(Double.self, forKey: .value))
        case .gte: self = .gte(try container.decode(Double.self, forKey: .value))
        case .between:
            self = .between(
                min: try container.decode(Double.self, forKey: .min),
                max: try container.decode(Double.self, forKey: .max)
            )
        case .within:
            self = .within(
                target: try container.decode(Double.self, forKey: .target),
                tolerance: try container.decode(Double.self, forKey: .tolerance)
            )
        }
        do {
            try validate()
        } catch {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: error.localizedDescription
            ))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .eq(let value):
            try container.encode(Kind.eq, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .ne(let value):
            try container.encode(Kind.ne, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .lt(let value):
            try container.encode(Kind.lt, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .lte(let value):
            try container.encode(Kind.lte, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .gt(let value):
            try container.encode(Kind.gt, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .gte(let value):
            try container.encode(Kind.gte, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .between(let minValue, let maxValue):
            try container.encode(Kind.between, forKey: .kind)
            try container.encode(minValue, forKey: .min)
            try container.encode(maxValue, forKey: .max)
        case .within(let target, let tolerance):
            try container.encode(Kind.within, forKey: .kind)
            try container.encode(target, forKey: .target)
            try container.encode(tolerance, forKey: .tolerance)
        }
    }

    public func validate() throws {
        switch self {
        case .eq(let value), .ne(let value), .lt(let value), .lte(let value), .gt(let value), .gte(let value):
            guard value.isFinite else {
                throw LuttyError.message("Numeric comparison values must be finite.")
            }
        case .between(let minValue, let maxValue):
            guard minValue.isFinite, maxValue.isFinite else {
                throw LuttyError.message("Numeric range bounds must be finite.")
            }
            guard minValue <= maxValue else {
                throw LuttyError.message("Numeric range minimum must be less than or equal to maximum.")
            }
        case .within(let target, let tolerance):
            guard target.isFinite, tolerance.isFinite else {
                throw LuttyError.message("Numeric tolerance values must be finite.")
            }
            guard tolerance >= 0 else {
                throw LuttyError.message("Numeric comparison tolerance must be non-negative.")
            }
        }
    }

    public func matches(_ value: Double, equalityEpsilon: Double = 0) -> Bool {
        guard value.isFinite else { return false }
        switch self {
        case .eq(let expected):
            guard expected.isFinite else { return false }
            return equalityEpsilon > 0 ? abs(value - expected) <= equalityEpsilon : value == expected
        case .ne(let expected):
            guard expected.isFinite else { return false }
            return equalityEpsilon > 0 ? abs(value - expected) > equalityEpsilon : value != expected
        case .lt(let expected):
            return expected.isFinite && value < expected
        case .lte(let expected):
            return expected.isFinite && value <= expected
        case .gt(let expected):
            return expected.isFinite && value > expected
        case .gte(let expected):
            return expected.isFinite && value >= expected
        case .between(let minValue, let maxValue):
            return minValue.isFinite && maxValue.isFinite && value >= minValue && value <= maxValue
        case .within(let target, let tolerance):
            return target.isFinite && tolerance.isFinite && tolerance >= 0 && abs(value - target) <= tolerance
        }
    }

    public var summary: String {
        switch self {
        case .eq(let value): "= \(Self.format(value))"
        case .ne(let value): "≠ \(Self.format(value))"
        case .lt(let value): "< \(Self.format(value))"
        case .lte(let value): "≤ \(Self.format(value))"
        case .gt(let value): "> \(Self.format(value))"
        case .gte(let value): "≥ \(Self.format(value))"
        case .between(let minValue, let maxValue): "between \(Self.format(minValue)) and \(Self.format(maxValue))"
        case .within(let target, let tolerance): "within \(Self.format(target)) ± \(Self.format(tolerance))"
        }
    }

    /// Plain-English comparison clause used by the shared sentence formatter (`UX-241`), e.g. `"is under 60 s"`.
    public func sentenceFragment(unit: String? = nil) -> String {
        func formatted(_ value: Double) -> String {
            let base = Self.format(value)
            guard let unit, !unit.isEmpty else { return base }
            return "\(base) \(unit)"
        }
        switch self {
        case .eq(let value): return "is \(formatted(value))"
        case .ne(let value): return "is not \(formatted(value))"
        case .lt(let value): return "is under \(formatted(value))"
        case .lte(let value): return "is at most \(formatted(value))"
        case .gt(let value): return "is over \(formatted(value))"
        case .gte(let value): return "is at least \(formatted(value))"
        case .between(let minValue, let maxValue):
            return "is between \(Self.format(minValue)) and \(formatted(maxValue))"
        case .within(let target, let tolerance):
            return "is within \(formatted(target)) ± \(Self.format(tolerance))"
        }
    }

    package static func format(_ value: Double) -> String {
        guard value.isFinite else { return "\(value)" }
        if value.rounded() == value, abs(value) < 1e12 {
            return String(Int64(value))
        }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

public struct StringComparison: Codable, Equatable, Sendable {
    public static let maxPatternUTF8Bytes = 1_024

    public enum Operator: String, CaseIterable, Codable, Equatable, Sendable {
        case equals
        case notEquals
        case contains
        case notContains
        case prefix
        case suffix
        case matches
    }

    public var op: Operator
    public var value: String
    public var caseSensitive: Bool

    public init(op: Operator, value: String, caseSensitive: Bool = false) {
        self.op = op
        self.value = value
        self.caseSensitive = caseSensitive
    }

    public static func equals(_ value: String, caseSensitive: Bool = false) -> Self {
        Self(op: .equals, value: value, caseSensitive: caseSensitive)
    }

    public static func notEquals(_ value: String, caseSensitive: Bool = false) -> Self {
        Self(op: .notEquals, value: value, caseSensitive: caseSensitive)
    }

    public static func contains(_ value: String, caseSensitive: Bool = false) -> Self {
        Self(op: .contains, value: value, caseSensitive: caseSensitive)
    }

    public static func notContains(_ value: String, caseSensitive: Bool = false) -> Self {
        Self(op: .notContains, value: value, caseSensitive: caseSensitive)
    }

    public static func prefix(_ value: String, caseSensitive: Bool = false) -> Self {
        Self(op: .prefix, value: value, caseSensitive: caseSensitive)
    }

    public static func suffix(_ value: String, caseSensitive: Bool = false) -> Self {
        Self(op: .suffix, value: value, caseSensitive: caseSensitive)
    }

    public static func matches(_ pattern: String, caseSensitive: Bool = false) -> Self {
        Self(op: .matches, value: pattern, caseSensitive: caseSensitive)
    }

    private enum CodingKeys: String, CodingKey {
        case op, value, caseSensitive
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(in: raw, allowed: ["op", "value", "caseSensitive"], context: "string comparison")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        op = try container.decode(Operator.self, forKey: .op)
        value = try container.decode(String.self, forKey: .value)
        caseSensitive = try container.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
        do {
            try validate()
        } catch {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: error.localizedDescription
            ))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(op, forKey: .op)
        try container.encode(value, forKey: .value)
        if caseSensitive {
            try container.encode(caseSensitive, forKey: .caseSensitive)
        }
    }

    public func validate() throws {
        guard value.utf8.count <= Self.maxPatternUTF8Bytes else {
            throw LuttyError.message("String comparison pattern exceeds \(Self.maxPatternUTF8Bytes) bytes.")
        }
    }

    public func matches(_ candidate: String) -> Bool {
        let lhs = caseSensitive ? candidate : candidate.lowercased()
        let rhs = caseSensitive ? value : value.lowercased()
        switch op {
        case .equals:
            return lhs == rhs
        case .notEquals:
            return lhs != rhs
        case .contains:
            return rhs.isEmpty ? true : lhs.contains(rhs)
        case .notContains:
            return rhs.isEmpty ? false : !lhs.contains(rhs)
        case .prefix:
            return lhs.hasPrefix(rhs)
        case .suffix:
            return lhs.hasSuffix(rhs)
        case .matches:
            return Self.globMatches(text: lhs, pattern: rhs, caseSensitive: true)
        }
    }

    /// Deterministic two-pointer glob matcher supporting `*` (zero or more characters) and `?` (one character).
    /// Runs without recursion or exponential backtracking.
    public static func globMatches(text: String, pattern: String, caseSensitive: Bool = false) -> Bool {
        let t = Array(caseSensitive ? text : text.lowercased())
        let p = Array(caseSensitive ? pattern : pattern.lowercased())
        var ti = 0
        var pi = 0
        var starIdx: Int? = nil
        var matchIdx = 0

        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) {
                ti += 1
                pi += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = ti
                pi += 1
            } else if let star = starIdx {
                pi = star + 1
                matchIdx += 1
                ti = matchIdx
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" {
            pi += 1
        }
        return pi == p.count
    }

    public var summary: String {
        let verb: String = switch op {
        case .equals: "is"
        case .notEquals: "is not"
        case .contains: "contains"
        case .notContains: "does not contain"
        case .prefix: "starts with"
        case .suffix: "ends with"
        case .matches: "matches"
        }
        return "\(verb) \"\(value)\""
    }
}

public enum DateComparison: Codable, Equatable, Sendable {
    case before(Date)
    case after(Date)
    case between(start: Date, end: Date)
    case withinDays(Double)

    private enum Kind: String, Codable {
        case before, after, between, withinDays
    }

    private enum CodingKeys: String, CodingKey {
        case kind, date, start, end, days
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let allowed: Set<String> = switch kind {
        case .before, .after: ["kind", "date"]
        case .between: ["kind", "start", "end"]
        case .withinDays: ["kind", "days"]
        }
        try rejectUnknownWorkflowKeys(in: raw, allowed: allowed, context: "date comparison")

        switch kind {
        case .before:
            self = .before(try container.decode(Date.self, forKey: .date))
        case .after:
            self = .after(try container.decode(Date.self, forKey: .date))
        case .between:
            self = .between(
                start: try container.decode(Date.self, forKey: .start),
                end: try container.decode(Date.self, forKey: .end)
            )
        case .withinDays:
            self = .withinDays(try container.decode(Double.self, forKey: .days))
        }
        do {
            try validate()
        } catch {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: error.localizedDescription
            ))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .before(let date):
            try container.encode(Kind.before, forKey: .kind)
            try container.encode(date, forKey: .date)
        case .after(let date):
            try container.encode(Kind.after, forKey: .kind)
            try container.encode(date, forKey: .date)
        case .between(let start, let end):
            try container.encode(Kind.between, forKey: .kind)
            try container.encode(start, forKey: .start)
            try container.encode(end, forKey: .end)
        case .withinDays(let days):
            try container.encode(Kind.withinDays, forKey: .kind)
            try container.encode(days, forKey: .days)
        }
    }

    public func validate() throws {
        switch self {
        case .before(let date), .after(let date):
            guard date.timeIntervalSinceReferenceDate.isFinite else {
                throw LuttyError.message("Date comparison value must be finite.")
            }
        case .between(let start, let end):
            guard start.timeIntervalSinceReferenceDate.isFinite,
                  end.timeIntervalSinceReferenceDate.isFinite else {
                throw LuttyError.message("Date range bounds must be finite.")
            }
            guard start <= end else {
                throw LuttyError.message("Date range start must be on or before end.")
            }
        case .withinDays(let days):
            guard days.isFinite, days >= 0 else {
                throw LuttyError.message("Date comparison days must be finite and non-negative.")
            }
        }
    }

    public func matches(_ date: Date, referenceDate: Date) -> Bool {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return false }
        switch self {
        case .before(let limit):
            return limit.timeIntervalSinceReferenceDate.isFinite && date < limit
        case .after(let limit):
            return limit.timeIntervalSinceReferenceDate.isFinite && date > limit
        case .between(let start, let end):
            return start.timeIntervalSinceReferenceDate.isFinite &&
                end.timeIntervalSinceReferenceDate.isFinite &&
                date >= start && date <= end
        case .withinDays(let days):
            guard referenceDate.timeIntervalSinceReferenceDate.isFinite,
                  days.isFinite, days >= 0 else { return false }
            let earliest = referenceDate.addingTimeInterval(-days * 86_400)
            return date >= earliest && date <= referenceDate
        }
    }

    public var summary: String {
        switch self {
        case .before(let date): "before \(Self.format(date))"
        case .after(let date): "after \(Self.format(date))"
        case .between(let start, let end): "between \(Self.format(start)) and \(Self.format(end))"
        case .withinDays(let days): "within \(NumericComparison.format(days)) days"
        }
    }

    /// Plain-English date clause used by the shared sentence formatter (`UX-241`).
    public var sentenceFragment: String {
        switch self {
        case .before(let date): "is before \(Self.shortDate(date))"
        case .after(let date): "is after \(Self.shortDate(date))"
        case .between(let start, let end): "is between \(Self.shortDate(start)) and \(Self.shortDate(end))"
        case .withinDays(let days):
            "is within \(NumericComparison.format(days)) \(days == 1 ? "day" : "days")"
        }
    }

    private static func format(_ date: Date) -> String {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return "invalid-date" }
        return date.ISO8601Format()
    }

    private static func shortDate(_ date: Date) -> String {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return "invalid date" }
        return String(date.ISO8601Format().prefix(10))
    }
}

public enum WorkflowMediaKind: String, CaseIterable, Codable, Equatable, Sendable {
    case photo
    case video

    public var displayTitle: String {
        switch self {
        case .photo: "Photo"
        case .video: "Video"
        }
    }
}

public enum WorkflowEqualityOperator: String, CaseIterable, Codable, Equatable, Sendable {
    case equals
    case notEquals

    public var symbol: String {
        switch self {
        case .equals: "=="
        case .notEquals: "!="
        }
    }

    public var sentenceVerb: String {
        switch self {
        case .equals: "is"
        case .notEquals: "is not"
        }
    }
}

public enum WorkflowSetOperator: String, CaseIterable, Codable, Equatable, Sendable {
    case equals
    case notEquals
    case inSet

    public var symbol: String {
        switch self {
        case .equals: "=="
        case .notEquals: "!="
        case .inSet: "in"
        }
    }

    public var sentenceVerb: String {
        switch self {
        case .equals: "is"
        case .notEquals: "is not"
        case .inSet: "is"
        }
    }
}

public enum WorkflowDynamicRange: String, CaseIterable, Codable, Equatable, Sendable {
    case hdrHLG = "hdr-hlg"
    case hdrPQ = "hdr-pq"
    case log = "log"
    case slog3 = "slog3"
    case appleLog = "apple-log"
    case sdrRec709 = "sdr-rec709"

    public var displayTitle: String {
        switch self {
        case .hdrHLG: "HDR HLG"
        case .hdrPQ: "HDR PQ"
        case .log: "Log"
        case .slog3: "S-Log3"
        case .appleLog: "Apple Log"
        case .sdrRec709: "SDR Rec.709"
        }
    }

    public static func matchingRanges(input: InputProfile, transfer: VideoTransfer?) -> Set<WorkflowDynamicRange> {
        var ranges: Set<WorkflowDynamicRange> = []
        if input == .slog3Cine || input == .slog3Gamut3 {
            ranges.insert(.slog3)
        }
        if input == .appleLog {
            ranges.insert(.appleLog)
        }
        if input.isLog {
            ranges.insert(.log)
        }
        if input == .hlg || (input == .display && transfer == .hlg) {
            ranges.insert(.hdrHLG)
        }
        if input == .pq || (input == .display && transfer == .pq) {
            ranges.insert(.hdrPQ)
        }
        if !input.isLog && input != .hlg && input != .pq && transfer?.isHDR != true {
            ranges.insert(.sdrRec709)
        }
        return ranges
    }
}

public struct WorkflowLibraryFilterSpec: Codable, Equatable, Sendable {
    public static let builtInPresets: Set<String> = [
        "picks", "rejects", "unmarked", "videos", "photos",
        "hdr", "has-audio", "has-moments", "has-location", "too-short",
    ]

    public var preset: String?
    public var search: String?
    public var kind: LibraryFilter.Kind?
    public var mark: MediaMark?
    public var orientation: MediaMetadata.Orientation?
    public var minSeconds: Double?
    public var maxSeconds: Double?
    public var hasAudio: Bool?
    public var hdr: Bool?
    public var hasLocation: Bool?
    public var flag: MediaMetadata.Flag?
    public var moments: MediaGrouping.MomentFilter?

    public init(
        preset: String? = nil,
        search: String? = nil,
        kind: LibraryFilter.Kind? = nil,
        mark: MediaMark? = nil,
        orientation: MediaMetadata.Orientation? = nil,
        minSeconds: Double? = nil,
        maxSeconds: Double? = nil,
        hasAudio: Bool? = nil,
        hdr: Bool? = nil,
        hasLocation: Bool? = nil,
        flag: MediaMetadata.Flag? = nil,
        moments: MediaGrouping.MomentFilter? = nil
    ) {
        self.preset = preset
        self.search = search
        self.kind = kind
        self.mark = mark
        self.orientation = orientation
        self.minSeconds = minSeconds
        self.maxSeconds = maxSeconds
        self.hasAudio = hasAudio
        self.hdr = hdr
        self.hasLocation = hasLocation
        self.flag = flag
        self.moments = moments
    }

    private enum CodingKeys: String, CodingKey {
        case preset, search, kind, mark, orientation, minSeconds, maxSeconds, hasAudio, hdr, hasLocation, flag, moments
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        let allowed: Set<String> = [
            "preset", "search", "kind", "mark", "orientation", "minSeconds",
            "maxSeconds", "hasAudio", "hdr", "hasLocation", "flag", "moments",
        ]
        try rejectUnknownWorkflowKeys(in: raw, allowed: allowed, context: "library filter")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decodeIfPresent(String.self, forKey: .preset)
        search = try container.decodeIfPresent(String.self, forKey: .search)
        kind = try container.decodeIfPresent(LibraryFilter.Kind.self, forKey: .kind)
        mark = try container.decodeIfPresent(MediaMark.self, forKey: .mark)
        orientation = try container.decodeIfPresent(MediaMetadata.Orientation.self, forKey: .orientation)
        minSeconds = try container.decodeIfPresent(Double.self, forKey: .minSeconds)
        maxSeconds = try container.decodeIfPresent(Double.self, forKey: .maxSeconds)
        hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio)
        hdr = try container.decodeIfPresent(Bool.self, forKey: .hdr)
        hasLocation = try container.decodeIfPresent(Bool.self, forKey: .hasLocation)
        flag = try container.decodeIfPresent(MediaMetadata.Flag.self, forKey: .flag)
        moments = try container.decodeIfPresent(MediaGrouping.MomentFilter.self, forKey: .moments)
        do {
            try validate()
        } catch {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: error.localizedDescription
            ))
        }
    }

    public func validate() throws {
        if let preset {
            let trimmed = preset.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, preset.utf8.count <= 128 else {
                throw LuttyError.message("Library filter preset name must be non-empty and at most 128 bytes.")
            }
        }
        if let search, search.utf8.count > StringComparison.maxPatternUTF8Bytes {
            throw LuttyError.message("Library filter search text exceeds \(StringComparison.maxPatternUTF8Bytes) bytes.")
        }
        if let minSeconds, !minSeconds.isFinite || minSeconds < 0 {
            throw LuttyError.message("Minimum duration must be a finite, nonnegative number of seconds.")
        }
        if let maxSeconds, !maxSeconds.isFinite || maxSeconds < 0 {
            throw LuttyError.message("Maximum duration must be a finite, nonnegative number of seconds.")
        }
        if let minSeconds, let maxSeconds, minSeconds > maxSeconds {
            throw LuttyError.message("Minimum duration must be less than or equal to maximum duration.")
        }
        let hasInline = !(search?.isEmpty ?? true) || kind != nil || mark != nil || orientation != nil ||
            minSeconds != nil || maxSeconds != nil || hasAudio != nil || hdr != nil ||
            hasLocation != nil || flag != nil || moments != nil
        guard preset != nil || hasInline else {
            throw LuttyError.message("Library filter condition must specify a preset or at least one filter field.")
        }
    }

    public var summary: String {
        var parts: [String] = []
        if let preset { parts.append("preset=\(preset)") }
        if let search, !search.isEmpty { parts.append("search=\"\(search)\"") }
        if let kind { parts.append("kind=\(kind.rawValue)") }
        if let mark { parts.append("mark=\(mark.rawValue)") }
        if let orientation { parts.append("orientation=\(orientation.rawValue)") }
        if let minSeconds { parts.append("min=\(NumericComparison.format(minSeconds))s") }
        if let maxSeconds { parts.append("max=\(NumericComparison.format(maxSeconds))s") }
        if let hasAudio { parts.append("hasAudio=\(hasAudio)") }
        if let hdr { parts.append("hdr=\(hdr)") }
        if let hasLocation { parts.append("hasLocation=\(hasLocation)") }
        if let flag { parts.append("flag=\(flag.rawValue)") }
        if let moments { parts.append("moments=\(moments.rawValue)") }
        return parts.joined(separator: ", ")
    }

    public var sentenceSummary: String {
        var parts: [String] = []
        if let preset {
            let formatted = preset.replacingOccurrences(of: "-", with: " ").capitalized
            parts.append(formatted)
        }
        if let search, !search.isEmpty { parts.append("matches \"\(search)\"") }
        if let kind {
            switch kind {
            case .all: break
            case .still: parts.append("Photos")
            case .video: parts.append("Videos")
            }
        }
        if let mark { parts.append(mark.title) }
        if let orientation { parts.append(orientation.rawValue.capitalized) }
        if let minSeconds, let maxSeconds {
            parts.append("\(NumericComparison.format(minSeconds))–\(NumericComparison.format(maxSeconds)) s")
        } else if let minSeconds {
            parts.append("at least \(NumericComparison.format(minSeconds)) s")
        } else if let maxSeconds {
            parts.append("under \(NumericComparison.format(maxSeconds)) s")
        }
        if let hasAudio { parts.append(hasAudio ? "Has Audio" : "No Audio") }
        if let hdr { parts.append(hdr ? "HDR" : "SDR") }
        if let hasLocation { parts.append(hasLocation ? "Has Location" : "No Location") }
        if let flag { parts.append(flag.rawValue.replacingOccurrences(of: "-", with: " ").capitalized) }
        if let moments { parts.append(moments.rawValue.replacingOccurrences(of: "-", with: " ").capitalized) }
        return parts.isEmpty ? "All files" : parts.joined(separator: ", ")
    }
}

// MARK: - WorkflowPredicate

public enum WorkflowPredicate: Codable, Equatable, Sendable {
    // 1. Media Kind & Format
    case mediaKind(WorkflowEqualityOperator, WorkflowMediaKind)
    case isRAW(Bool)
    case fileExtension(WorkflowSetOperator, [String])
    case videoCodec(WorkflowSetOperator, [String])
    case hasAlpha(Bool)
    case dynamicRange(WorkflowSetOperator, [WorkflowDynamicRange])

    // 2. Geometry & Timing
    case orientation(WorkflowEqualityOperator, MediaMetadata.Orientation)
    case aspectRatio(NumericComparison)
    case width(NumericComparison)
    case height(NumericComparison)
    case longEdge(NumericComparison)
    case duration(NumericComparison)
    case frameRate(NumericComparison)

    // 3. Metadata & File Filters
    case filename(StringComparison)
    case folderName(StringComparison)
    case cameraMake(StringComparison)
    case cameraModel(StringComparison)
    case lens(StringComparison)
    case iso(NumericComparison)
    case captureDate(DateComparison)
    case hasGPS(Bool)
    case placeName(StringComparison)
    case libraryFilter(WorkflowLibraryFilterSpec)

    // 4. Audio & Analysis
    case hasAudio(Bool)
    case hasSpeech(Bool)
    case integratedLoudnessLUFS(NumericComparison)
    case cullMark(WorkflowSetOperator, [MediaMark])
    case isBestInBurst(Bool)
    case cullQualityScore(NumericComparison)
    case momentsCount(NumericComparison)

    // 5. Edit State
    case hasStyle(Bool)
    case hasCrop(Bool)
    case hasTimelineEdits(Bool)
    case hasRetouch(Bool)
    case hasSmartMask(Bool)
    case isEdited(Bool)

    private enum Kind: String, Codable {
        case mediaKind, isRAW, fileExtension, videoCodec, hasAlpha, dynamicRange
        case orientation, aspectRatio, width, height, longEdge, duration, frameRate
        case filename, folderName, cameraMake, cameraModel, lens, iso, captureDate, hasGPS, placeName, libraryFilter
        case hasAudio, hasSpeech, integratedLoudnessLUFS, cullMark, isBestInBurst, cullQualityScore, momentsCount
        case hasStyle, hasCrop, hasTimelineEdits, hasRetouch, hasSmartMask, isEdited
    }

    private enum CodingKeys: String, CodingKey {
        case kind, op, value, values, comparison, filter
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let allowed: Set<String> = switch kind {
        case .mediaKind, .orientation:
            ["kind", "op", "value"]
        case .fileExtension, .videoCodec, .dynamicRange, .cullMark:
            ["kind", "op", "values"]
        case .isRAW, .hasAlpha, .hasGPS, .hasAudio, .hasSpeech, .isBestInBurst,
             .hasStyle, .hasCrop, .hasTimelineEdits, .hasRetouch, .hasSmartMask, .isEdited:
            ["kind", "value"]
        case .aspectRatio, .width, .height, .longEdge, .duration, .frameRate,
             .filename, .folderName, .cameraMake, .cameraModel, .lens, .iso, .captureDate, .placeName,
             .integratedLoudnessLUFS, .cullQualityScore, .momentsCount:
            ["kind", "comparison"]
        case .libraryFilter:
            ["kind", "filter"]
        }
        try rejectUnknownWorkflowKeys(in: raw, allowed: allowed, context: "workflow predicate")

        switch kind {
        case .mediaKind:
            self = .mediaKind(
                try container.decode(WorkflowEqualityOperator.self, forKey: .op),
                try container.decode(WorkflowMediaKind.self, forKey: .value)
            )
        case .isRAW:
            self = .isRAW(try container.decode(Bool.self, forKey: .value))
        case .fileExtension:
            self = .fileExtension(
                try container.decode(WorkflowSetOperator.self, forKey: .op),
                try container.decode([String].self, forKey: .values)
            )
        case .videoCodec:
            self = .videoCodec(
                try container.decode(WorkflowSetOperator.self, forKey: .op),
                try container.decode([String].self, forKey: .values)
            )
        case .hasAlpha:
            self = .hasAlpha(try container.decode(Bool.self, forKey: .value))
        case .dynamicRange:
            self = .dynamicRange(
                try container.decode(WorkflowSetOperator.self, forKey: .op),
                try container.decode([WorkflowDynamicRange].self, forKey: .values)
            )
        case .orientation:
            self = .orientation(
                try container.decode(WorkflowEqualityOperator.self, forKey: .op),
                try container.decode(MediaMetadata.Orientation.self, forKey: .value)
            )
        case .aspectRatio:
            self = .aspectRatio(try container.decode(NumericComparison.self, forKey: .comparison))
        case .width:
            self = .width(try container.decode(NumericComparison.self, forKey: .comparison))
        case .height:
            self = .height(try container.decode(NumericComparison.self, forKey: .comparison))
        case .longEdge:
            self = .longEdge(try container.decode(NumericComparison.self, forKey: .comparison))
        case .duration:
            self = .duration(try container.decode(NumericComparison.self, forKey: .comparison))
        case .frameRate:
            self = .frameRate(try container.decode(NumericComparison.self, forKey: .comparison))
        case .filename:
            self = .filename(try container.decode(StringComparison.self, forKey: .comparison))
        case .folderName:
            self = .folderName(try container.decode(StringComparison.self, forKey: .comparison))
        case .cameraMake:
            self = .cameraMake(try container.decode(StringComparison.self, forKey: .comparison))
        case .cameraModel:
            self = .cameraModel(try container.decode(StringComparison.self, forKey: .comparison))
        case .lens:
            self = .lens(try container.decode(StringComparison.self, forKey: .comparison))
        case .iso:
            self = .iso(try container.decode(NumericComparison.self, forKey: .comparison))
        case .captureDate:
            self = .captureDate(try container.decode(DateComparison.self, forKey: .comparison))
        case .hasGPS:
            self = .hasGPS(try container.decode(Bool.self, forKey: .value))
        case .placeName:
            self = .placeName(try container.decode(StringComparison.self, forKey: .comparison))
        case .libraryFilter:
            self = .libraryFilter(try container.decode(WorkflowLibraryFilterSpec.self, forKey: .filter))
        case .hasAudio:
            self = .hasAudio(try container.decode(Bool.self, forKey: .value))
        case .hasSpeech:
            self = .hasSpeech(try container.decode(Bool.self, forKey: .value))
        case .integratedLoudnessLUFS:
            self = .integratedLoudnessLUFS(try container.decode(NumericComparison.self, forKey: .comparison))
        case .cullMark:
            self = .cullMark(
                try container.decode(WorkflowSetOperator.self, forKey: .op),
                try container.decode([MediaMark].self, forKey: .values)
            )
        case .isBestInBurst:
            self = .isBestInBurst(try container.decode(Bool.self, forKey: .value))
        case .cullQualityScore:
            self = .cullQualityScore(try container.decode(NumericComparison.self, forKey: .comparison))
        case .momentsCount:
            self = .momentsCount(try container.decode(NumericComparison.self, forKey: .comparison))
        case .hasStyle:
            self = .hasStyle(try container.decode(Bool.self, forKey: .value))
        case .hasCrop:
            self = .hasCrop(try container.decode(Bool.self, forKey: .value))
        case .hasTimelineEdits:
            self = .hasTimelineEdits(try container.decode(Bool.self, forKey: .value))
        case .hasRetouch:
            self = .hasRetouch(try container.decode(Bool.self, forKey: .value))
        case .hasSmartMask:
            self = .hasSmartMask(try container.decode(Bool.self, forKey: .value))
        case .isEdited:
            self = .isEdited(try container.decode(Bool.self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .mediaKind(let op, let value):
            try container.encode(Kind.mediaKind, forKey: .kind)
            try container.encode(op, forKey: .op)
            try container.encode(value, forKey: .value)
        case .isRAW(let value):
            try container.encode(Kind.isRAW, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .fileExtension(let op, let values):
            try container.encode(Kind.fileExtension, forKey: .kind)
            try container.encode(op, forKey: .op)
            try container.encode(values, forKey: .values)
        case .videoCodec(let op, let values):
            try container.encode(Kind.videoCodec, forKey: .kind)
            try container.encode(op, forKey: .op)
            try container.encode(values, forKey: .values)
        case .hasAlpha(let value):
            try container.encode(Kind.hasAlpha, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .dynamicRange(let op, let values):
            try container.encode(Kind.dynamicRange, forKey: .kind)
            try container.encode(op, forKey: .op)
            try container.encode(values, forKey: .values)
        case .orientation(let op, let value):
            try container.encode(Kind.orientation, forKey: .kind)
            try container.encode(op, forKey: .op)
            try container.encode(value, forKey: .value)
        case .aspectRatio(let cmp):
            try container.encode(Kind.aspectRatio, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .width(let cmp):
            try container.encode(Kind.width, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .height(let cmp):
            try container.encode(Kind.height, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .longEdge(let cmp):
            try container.encode(Kind.longEdge, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .duration(let cmp):
            try container.encode(Kind.duration, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .frameRate(let cmp):
            try container.encode(Kind.frameRate, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .filename(let cmp):
            try container.encode(Kind.filename, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .folderName(let cmp):
            try container.encode(Kind.folderName, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .cameraMake(let cmp):
            try container.encode(Kind.cameraMake, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .cameraModel(let cmp):
            try container.encode(Kind.cameraModel, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .lens(let cmp):
            try container.encode(Kind.lens, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .iso(let cmp):
            try container.encode(Kind.iso, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .captureDate(let cmp):
            try container.encode(Kind.captureDate, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .hasGPS(let value):
            try container.encode(Kind.hasGPS, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .placeName(let cmp):
            try container.encode(Kind.placeName, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .libraryFilter(let spec):
            try container.encode(Kind.libraryFilter, forKey: .kind)
            try container.encode(spec, forKey: .filter)
        case .hasAudio(let value):
            try container.encode(Kind.hasAudio, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .hasSpeech(let value):
            try container.encode(Kind.hasSpeech, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .integratedLoudnessLUFS(let cmp):
            try container.encode(Kind.integratedLoudnessLUFS, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .cullMark(let op, let values):
            try container.encode(Kind.cullMark, forKey: .kind)
            try container.encode(op, forKey: .op)
            try container.encode(values, forKey: .values)
        case .isBestInBurst(let value):
            try container.encode(Kind.isBestInBurst, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .cullQualityScore(let cmp):
            try container.encode(Kind.cullQualityScore, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .momentsCount(let cmp):
            try container.encode(Kind.momentsCount, forKey: .kind)
            try container.encode(cmp, forKey: .comparison)
        case .hasStyle(let value):
            try container.encode(Kind.hasStyle, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .hasCrop(let value):
            try container.encode(Kind.hasCrop, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .hasTimelineEdits(let value):
            try container.encode(Kind.hasTimelineEdits, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .hasRetouch(let value):
            try container.encode(Kind.hasRetouch, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .hasSmartMask(let value):
            try container.encode(Kind.hasSmartMask, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .isEdited(let value):
            try container.encode(Kind.isEdited, forKey: .kind)
            try container.encode(value, forKey: .value)
        }
    }

    public func validate() throws {
        switch self {
        case .mediaKind, .isRAW, .hasAlpha, .orientation, .hasGPS, .hasAudio, .hasSpeech,
             .isBestInBurst, .hasStyle, .hasCrop, .hasTimelineEdits, .hasRetouch, .hasSmartMask, .isEdited:
            break
        case .fileExtension(_, let values):
            guard !values.isEmpty, values.count <= 64 else {
                throw LuttyError.message("File extension condition needs 1 to 64 extensions.")
            }
            for ext in values {
                let normalized = Self.normalizeExtension(ext)
                guard !normalized.isEmpty, normalized.utf8.count <= 32 else {
                    throw LuttyError.message("File extension values must be non-empty and at most 32 bytes.")
                }
            }
        case .videoCodec(_, let values):
            guard !values.isEmpty, values.count <= 64 else {
                throw LuttyError.message("Video codec condition needs 1 to 64 codec values.")
            }
            for codec in values {
                let trimmed = codec.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.utf8.count <= 64 else {
                    throw LuttyError.message("Video codec values must be non-empty and at most 64 bytes.")
                }
            }
        case .dynamicRange(_, let values):
            guard !values.isEmpty else {
                throw LuttyError.message("Dynamic range condition needs at least one profile.")
            }
        case .cullMark(_, let values):
            guard !values.isEmpty else {
                throw LuttyError.message("Cull mark condition needs at least one mark value.")
            }
        case .aspectRatio(let cmp), .width(let cmp), .height(let cmp), .longEdge(let cmp),
             .duration(let cmp), .frameRate(let cmp), .iso(let cmp),
             .integratedLoudnessLUFS(let cmp), .cullQualityScore(let cmp), .momentsCount(let cmp):
            try cmp.validate()
        case .filename(let cmp), .folderName(let cmp), .cameraMake(let cmp),
             .cameraModel(let cmp), .lens(let cmp), .placeName(let cmp):
            try cmp.validate()
        case .captureDate(let cmp):
            try cmp.validate()
        case .libraryFilter(let spec):
            try spec.validate()
        }
    }

    public var fieldName: String {
        switch self {
        case .mediaKind: "mediaKind"
        case .isRAW: "isRAW"
        case .fileExtension: "fileExtension"
        case .videoCodec: "videoCodec"
        case .hasAlpha: "hasAlpha"
        case .dynamicRange: "dynamicRange"
        case .orientation: "orientation"
        case .aspectRatio: "aspectRatio"
        case .width: "width"
        case .height: "height"
        case .longEdge: "longEdge"
        case .duration: "duration"
        case .frameRate: "frameRate"
        case .filename: "filename"
        case .folderName: "folderName"
        case .cameraMake: "cameraMake"
        case .cameraModel: "cameraModel"
        case .lens: "lens"
        case .iso: "iso"
        case .captureDate: "captureDate"
        case .hasGPS: "hasGPS"
        case .placeName: "placeName"
        case .libraryFilter: "libraryFilter"
        case .hasAudio: "hasAudio"
        case .hasSpeech: "hasSpeech"
        case .integratedLoudnessLUFS: "integratedLoudnessLUFS"
        case .cullMark: "cullMark"
        case .isBestInBurst: "isBestInBurst"
        case .cullQualityScore: "cullQualityScore"
        case .momentsCount: "momentsCount"
        case .hasStyle: "hasStyle"
        case .hasCrop: "hasCrop"
        case .hasTimelineEdits: "hasTimelineEdits"
        case .hasRetouch: "hasRetouch"
        case .hasSmartMask: "hasSmartMask"
        case .isEdited: "isEdited"
        }
    }

    /// Glossary-aligned display name for this predicate's field (`UX-001`, `UX-241`).
    public var displayFieldTitle: String {
        switch self {
        case .mediaKind: "Media Kind"
        case .isRAW: "Is RAW"
        case .fileExtension: "File Extension"
        case .videoCodec: "Video Codec"
        case .hasAlpha: "Has Alpha"
        case .dynamicRange: "Input Profile"
        case .orientation: "Orientation"
        case .aspectRatio: "Aspect Ratio"
        case .width: "Width"
        case .height: "Height"
        case .longEdge: "Long Edge"
        case .duration: "Duration"
        case .frameRate: "Frame Rate"
        case .filename: "Filename"
        case .folderName: "Folder Name"
        case .cameraMake: "Camera Make"
        case .cameraModel: "Camera Model"
        case .lens: "Lens"
        case .iso: "ISO"
        case .captureDate: "Capture Date"
        case .hasGPS: "Has GPS"
        case .placeName: "Place Name"
        case .libraryFilter: "Library Filter"
        case .hasAudio: "Has Audio"
        case .hasSpeech: "Has Speech"
        case .integratedLoudnessLUFS: "Audio Loudness"
        case .cullMark: "Cull Mark"
        case .isBestInBurst: "Best in Burst"
        case .cullQualityScore: "Score"
        case .momentsCount: "Moments Count"
        case .hasStyle: "Has Style"
        case .hasCrop: "Has Crop"
        case .hasTimelineEdits: "Has Timeline Edits"
        case .hasRetouch: "Has Retouch"
        case .hasSmartMask: "Has Smart Mask"
        case .isEdited: "Is Edited"
        }
    }

    /// True when this predicate depends on cached analysis or uncached header metadata (`UX-241`).
    public var needsAnalysis: Bool {
        switch self {
        case .integratedLoudnessLUFS, .hasSpeech, .cullQualityScore, .isBestInBurst,
             .momentsCount, .cameraModel, .placeName:
            return true
        default:
            return false
        }
    }

    /// Plain-English explanation shown when this predicate evaluates as missing/unavailable (`UX-241`, `UXP-9`).
    public var missingExplanation: String {
        switch self {
        case .integratedLoudnessLUFS:
            "No loudness analysis yet — evaluates as unavailable"
        case .hasSpeech:
            "No speech analysis yet — evaluates as unavailable"
        case .cullQualityScore:
            "No score analysis yet — evaluates as unavailable"
        case .isBestInBurst:
            "No burst analysis yet — evaluates as unavailable"
        case .momentsCount:
            "No moments analysis yet — evaluates as unavailable"
        case .cameraModel:
            "No camera model metadata yet — evaluates as unavailable"
        case .placeName:
            "No saved place name yet — evaluates as unavailable"
        case .cameraMake:
            "No camera make metadata yet — evaluates as unavailable"
        case .lens:
            "No lens metadata yet — evaluates as unavailable"
        case .iso:
            "No ISO metadata yet — evaluates as unavailable"
        case .captureDate:
            "No capture date metadata yet — evaluates as unavailable"
        case .duration:
            "No duration metadata yet — evaluates as unavailable"
        case .frameRate:
            "No frame rate metadata yet — evaluates as unavailable"
        case .videoCodec:
            "No video codec metadata yet — evaluates as unavailable"
        case .hasAudio:
            "No audio track metadata yet — evaluates as unavailable"
        case .hasAlpha:
            "No alpha channel metadata yet — evaluates as unavailable"
        case .orientation, .aspectRatio, .width, .height, .longEdge:
            "No dimensions metadata yet — evaluates as unavailable"
        default:
            "No \(displayFieldTitle.lowercased()) data yet — evaluates as unavailable"
        }
    }

    private static func formatDisjunction(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) or \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", or " + items[items.count - 1]
        }
    }

    /// Human-readable plain-English sentence shared by the App inspector, canvas cards, and CLI (`UX-241`).
    public var sentence: String {
        switch self {
        case .mediaKind(let op, let value):
            "Media Kind \(op.sentenceVerb) \(value.displayTitle)"
        case .isRAW(let value):
            value ? "Is RAW" : "Is not RAW"
        case .fileExtension(let op, let values):
            "File Extension \(op.sentenceVerb) \(Self.formatDisjunction(values.map { Self.normalizeExtension($0).uppercased() }))"
        case .videoCodec(let op, let values):
            "Video Codec \(op.sentenceVerb) \(Self.formatDisjunction(values))"
        case .hasAlpha(let value):
            value ? "Has Alpha Channel" : "Has no Alpha Channel"
        case .dynamicRange(let op, let values):
            "Input Profile \(op.sentenceVerb) \(Self.formatDisjunction(values.map(\.displayTitle)))"
        case .orientation(let op, let value):
            "Orientation \(op.sentenceVerb) \(value.rawValue.capitalized)"
        case .aspectRatio(let cmp):
            "Aspect Ratio \(cmp.sentenceFragment(unit: nil))"
        case .width(let cmp):
            "Width \(cmp.sentenceFragment(unit: "px"))"
        case .height(let cmp):
            "Height \(cmp.sentenceFragment(unit: "px"))"
        case .longEdge(let cmp):
            "Long Edge \(cmp.sentenceFragment(unit: "px"))"
        case .duration(let cmp):
            "Duration \(cmp.sentenceFragment(unit: "s"))"
        case .frameRate(let cmp):
            "Frame Rate \(cmp.sentenceFragment(unit: "fps"))"
        case .filename(let cmp):
            "Filename \(cmp.summary)"
        case .folderName(let cmp):
            "Folder Name \(cmp.summary)"
        case .cameraMake(let cmp):
            "Camera Make \(cmp.summary)"
        case .cameraModel(let cmp):
            "Camera Model \(cmp.summary)"
        case .lens(let cmp):
            "Lens \(cmp.summary)"
        case .iso(let cmp):
            "ISO \(cmp.sentenceFragment(unit: nil))"
        case .captureDate(let cmp):
            "Capture Date \(cmp.sentenceFragment)"
        case .hasGPS(let value):
            value ? "Has GPS" : "Has no GPS"
        case .placeName(let cmp):
            "Place Name \(cmp.summary)"
        case .libraryFilter(let spec):
            "Library Filter is \(spec.sentenceSummary)"
        case .hasAudio(let value):
            value ? "Has Audio Track" : "Has no Audio Track"
        case .hasSpeech(let value):
            value ? "Has Speech" : "Has no Speech"
        case .integratedLoudnessLUFS(let cmp):
            "Audio Loudness \(cmp.sentenceFragment(unit: "LUFS"))"
        case .cullMark(let op, let values):
            "Cull Mark \(op.sentenceVerb) \(Self.formatDisjunction(values.map(\.title)))"
        case .isBestInBurst(let value):
            value ? "Is Best in Burst" : "Is not Best in Burst"
        case .cullQualityScore(let cmp):
            "Score \(cmp.sentenceFragment(unit: nil))"
        case .momentsCount(let cmp):
            "Moments Count \(cmp.sentenceFragment(unit: nil))"
        case .hasStyle(let value):
            value ? "Has Style" : "Has no Style"
        case .hasCrop(let value):
            value ? "Has Crop" : "Has no Crop"
        case .hasTimelineEdits(let value):
            value ? "Has Timeline Edits" : "Has no Timeline Edits"
        case .hasRetouch(let value):
            value ? "Has Retouch" : "Has no Retouch"
        case .hasSmartMask(let value):
            value ? "Has Smart Mask" : "Has no Smart Mask"
        case .isEdited(let value):
            value ? "Is Edited" : "Is Unedited"
        }
    }

    public var summary: String { sentence }

    /// Concise observed value for this predicate against `context`, formatted for `"This file: Landscape · 2:14 → ..."`.
    public func observedFactText(in context: WorkflowMediaContext) -> String? {
        switch self {
        case .mediaKind:
            return context.isVideo ? "Video" : "Photo"
        case .isRAW:
            return context.isRAW ? "RAW" : "Not RAW"
        case .fileExtension:
            let ext = Self.normalizeExtension(context.fileExtension)
            return ext.isEmpty ? nil : ".\(ext.uppercased())"
        case .videoCodec:
            return context.videoCodec?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .hasAlpha:
            guard let hasAlpha = context.hasAlpha else { return nil }
            return hasAlpha ? "Alpha" : "No alpha"
        case .dynamicRange:
            let ranges = WorkflowDynamicRange.matchingRanges(input: context.grade.input, transfer: context.metadata?.transfer)
            let priority: [WorkflowDynamicRange] = [.slog3, .appleLog, .log, .hdrHLG, .hdrPQ, .sdrRec709]
            return priority.first(where: ranges.contains)?.displayTitle
        case .orientation:
            return context.metadata?.orientation?.rawValue.capitalized
        case .aspectRatio:
            guard let size = context.metadata?.pixelSize, size.width > 0, size.height > 0 else { return nil }
            return NumericComparison.format(Double(size.width) / Double(size.height))
        case .width:
            guard let width = context.metadata?.pixelSize?.width, width > 0 else { return nil }
            return "\(width) px wide"
        case .height:
            guard let height = context.metadata?.pixelSize?.height, height > 0 else { return nil }
            return "\(height) px tall"
        case .longEdge:
            guard let size = context.metadata?.pixelSize, size.width > 0, size.height > 0 else { return nil }
            return "\(max(size.width, size.height)) px"
        case .duration:
            guard let duration = context.metadata?.duration, duration.isFinite, duration >= 0 else { return nil }
            return Self.formatDurationFact(duration)
        case .frameRate:
            guard let fps = context.metadata?.frameRate, fps.isFinite, fps > 0 else { return nil }
            return "\(NumericComparison.format(fps)) fps"
        case .filename:
            return context.filename
        case .folderName:
            return context.folderName
        case .cameraMake:
            return context.metadata?.make?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .cameraModel:
            return context.metadata?.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .lens:
            return context.lens?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .iso:
            guard let iso = context.iso, iso.isFinite, iso > 0 else { return nil }
            return "ISO \(NumericComparison.format(iso))"
        case .captureDate:
            guard let date = context.metadata?.captureDate, date.timeIntervalSinceReferenceDate.isFinite else { return nil }
            return String(date.ISO8601Format().prefix(10))
        case .hasGPS:
            return MediaPlaces.Coordinate(context.metadata) != nil ? "Has GPS" : "No GPS"
        case .placeName:
            return context.placeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        case .libraryFilter:
            return context.mark.title
        case .hasAudio:
            if !context.isVideo { return "No audio" }
            guard let tracks = context.metadata?.audioTracks else { return nil }
            return tracks.isEmpty ? "No audio" : "Has audio"
        case .hasSpeech:
            guard let speech = context.hasSpeech else { return nil }
            return speech ? "Has speech" : "No speech"
        case .integratedLoudnessLUFS:
            guard let lufs = context.integratedLUFS, lufs.isFinite else { return nil }
            return "\(NumericComparison.format(lufs)) LUFS"
        case .cullMark:
            return context.mark.title
        case .isBestInBurst:
            guard let best = context.isBestInBurst else { return nil }
            return best ? "Best in burst" : "Not best in burst"
        case .cullQualityScore:
            guard let score = context.cullQualityScore, score.isFinite else { return nil }
            return "Score \(NumericComparison.format(score))"
        case .momentsCount:
            let count = max(0, context.momentsCount)
            return "\(count) \(count == 1 ? "moment" : "moments")"
        case .hasStyle:
            return Self.gradeHasStyle(context.grade) ? "Has style" : "No style"
        case .hasCrop:
            return Self.gradeHasCrop(context.grade) ? "Cropped" : "Uncropped"
        case .hasTimelineEdits:
            return context.grade.timeline.hasEdits ? "Timeline edited" : "No timeline edits"
        case .hasRetouch:
            let has = !context.grade.retouch.isEmpty || !context.grade.retouchOperations.isEmpty
            return has ? "Retouched" : "No retouch"
        case .hasSmartMask:
            return Self.gradeHasSmartMask(context.grade) ? "Has smart mask" : "No smart mask"
        case .isEdited:
            return Self.gradeIsEdited(context.grade, context: context) ? "Edited" : "Unedited"
        }
    }

    private static func formatDurationFact(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        if mins > 0 {
            return String(format: "%d:%02d", mins, secs)
        }
        return "\(NumericComparison.format(seconds)) s"
    }

    public func evaluate(against context: WorkflowMediaContext) -> WorkflowConditionEvaluation {
        switch self {
        case .mediaKind(let op, let expected):
            let observed: WorkflowMediaKind = context.isVideo ? .video : .photo
            let matched = op == .equals ? (observed == expected) : (observed != expected)
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: observed.rawValue)

        case .isRAW(let expected):
            let observed = context.isRAW
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .fileExtension(let op, let rawTargets):
            let observed = Self.normalizeExtension(context.fileExtension)
            let targets = rawTargets.map(Self.normalizeExtension)
            let contains = targets.contains(observed)
            let matched = op == .notEquals ? !contains : contains
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: observed)

        case .videoCodec(let op, let rawTargets):
            guard let rawObserved = context.videoCodec?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawObserved.isEmpty else {
                return .missing(summary: summary, field: fieldName)
            }
            let canonicalObserved = Self.canonicalVideoCodec(rawObserved)
            let anyMatch = rawTargets.contains { Self.videoCodecMatches(observedCanonical: canonicalObserved, target: $0) }
            let matched = op == .notEquals ? !anyMatch : anyMatch
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: canonicalObserved)

        case .hasAlpha(let expected):
            guard let observed = context.hasAlpha else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .dynamicRange(let op, let targets):
            let observedRanges = WorkflowDynamicRange.matchingRanges(
                input: context.grade.input,
                transfer: context.metadata?.transfer
            )
            let overlaps = !observedRanges.isDisjoint(with: Set(targets))
            let matched = op == .notEquals ? !overlaps : overlaps
            let observedText = observedRanges.map(\.rawValue).sorted().joined(separator: ",")
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: observedText)

        case .orientation(let op, let expected):
            guard let size = context.metadata?.pixelSize, size.width > 0, size.height > 0,
                  let observed = context.metadata?.orientation else {
                return .missing(summary: summary, field: fieldName)
            }
            let matched = op == .equals ? (observed == expected) : (observed != expected)
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: observed.rawValue)

        case .aspectRatio(let cmp):
            guard let size = context.metadata?.pixelSize, size.width > 0, size.height > 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            let ratio = Double(size.width) / Double(size.height)
            let matched = cmp.matches(ratio, equalityEpsilon: 0.01)
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: NumericComparison.format(ratio))

        case .width(let cmp):
            guard let width = context.metadata?.pixelSize?.width, width > 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            let value = Double(width)
            return .leaf(matched: cmp.matches(value), summary: summary, field: fieldName, observedValue: String(width))

        case .height(let cmp):
            guard let height = context.metadata?.pixelSize?.height, height > 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            let value = Double(height)
            return .leaf(matched: cmp.matches(value), summary: summary, field: fieldName, observedValue: String(height))

        case .longEdge(let cmp):
            guard let size = context.metadata?.pixelSize, size.width > 0, size.height > 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            let edge = max(size.width, size.height)
            return .leaf(matched: cmp.matches(Double(edge)), summary: summary, field: fieldName, observedValue: String(edge))

        case .duration(let cmp):
            guard let duration = context.metadata?.duration, duration.isFinite, duration >= 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(duration), summary: summary, field: fieldName, observedValue: NumericComparison.format(duration))

        case .frameRate(let cmp):
            guard let fps = context.metadata?.frameRate, fps.isFinite, fps > 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(fps), summary: summary, field: fieldName, observedValue: NumericComparison.format(fps))

        case .filename(let cmp):
            let name = context.filename
            return .leaf(matched: cmp.matches(name), summary: summary, field: fieldName, observedValue: name)

        case .folderName(let cmp):
            let folder = context.folderName
            return .leaf(matched: cmp.matches(folder), summary: summary, field: fieldName, observedValue: folder)

        case .cameraMake(let cmp):
            guard let make = context.metadata?.make?.trimmingCharacters(in: .whitespacesAndNewlines), !make.isEmpty else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(make), summary: summary, field: fieldName, observedValue: make)

        case .cameraModel(let cmp):
            guard let model = context.metadata?.model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(model), summary: summary, field: fieldName, observedValue: model)

        case .lens(let cmp):
            guard let lens = context.lens?.trimmingCharacters(in: .whitespacesAndNewlines), !lens.isEmpty else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(lens), summary: summary, field: fieldName, observedValue: lens)

        case .iso(let cmp):
            guard let iso = context.iso, iso.isFinite, iso > 0 else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(iso), summary: summary, field: fieldName, observedValue: NumericComparison.format(iso))

        case .captureDate(let cmp):
            guard let date = context.metadata?.captureDate, date.timeIntervalSinceReferenceDate.isFinite else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(
                matched: cmp.matches(date, referenceDate: context.referenceDate),
                summary: summary,
                field: fieldName,
                observedValue: date.ISO8601Format()
            )

        case .hasGPS(let expected):
            let observed = MediaPlaces.Coordinate(context.metadata) != nil
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .placeName(let cmp):
            guard let place = context.placeName?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(place), summary: summary, field: fieldName, observedValue: place)

        case .libraryFilter(let spec):
            return evaluateLibraryFilter(spec, against: context)

        case .hasAudio(let expected):
            if !context.isVideo {
                return .leaf(matched: expected == false, summary: summary, field: fieldName, observedValue: "false")
            }
            guard let tracks = context.metadata?.audioTracks else {
                return .missing(summary: summary, field: fieldName)
            }
            let observed = !tracks.isEmpty
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .hasSpeech(let expected):
            guard let observed = context.hasSpeech else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .integratedLoudnessLUFS(let cmp):
            guard let lufs = context.integratedLUFS, lufs.isFinite else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(lufs), summary: summary, field: fieldName, observedValue: NumericComparison.format(lufs))

        case .cullMark(let op, let values):
            let observed = context.mark
            let contains = values.contains(observed)
            let matched = op == .notEquals ? !contains : contains
            return .leaf(matched: matched, summary: summary, field: fieldName, observedValue: observed.rawValue)

        case .isBestInBurst(let expected):
            guard let observed = context.isBestInBurst else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .cullQualityScore(let cmp):
            guard let score = context.cullQualityScore, score.isFinite else {
                return .missing(summary: summary, field: fieldName)
            }
            return .leaf(matched: cmp.matches(score), summary: summary, field: fieldName, observedValue: NumericComparison.format(score))

        case .momentsCount(let cmp):
            let count = max(0, context.momentsCount)
            return .leaf(matched: cmp.matches(Double(count)), summary: summary, field: fieldName, observedValue: String(count))

        case .hasStyle(let expected):
            let observed = Self.gradeHasStyle(context.grade)
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .hasCrop(let expected):
            let observed = Self.gradeHasCrop(context.grade)
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .hasTimelineEdits(let expected):
            let observed = context.grade.timeline.hasEdits
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .hasRetouch(let expected):
            let observed = !context.grade.retouch.isEmpty || !context.grade.retouchOperations.isEmpty
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .hasSmartMask(let expected):
            let observed = Self.gradeHasSmartMask(context.grade)
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))

        case .isEdited(let expected):
            let observed = Self.gradeIsEdited(context.grade, context: context)
            return .leaf(matched: observed == expected, summary: summary, field: fieldName, observedValue: String(observed))
        }
    }

    private func evaluateLibraryFilter(
        _ spec: WorkflowLibraryFilterSpec,
        against context: WorkflowMediaContext
    ) -> WorkflowConditionEvaluation {
        if let rawPreset = spec.preset {
            let trimmed = rawPreset.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = trimmed.lowercased()
            let presetMatched: Bool
            switch normalized {
            case "picks":
                presetMatched = context.mark == .pick
            case "rejects":
                presetMatched = context.mark == .reject
            case "unmarked":
                presetMatched = context.mark == .unmarked
            case "videos":
                presetMatched = context.isVideo
            case "photos":
                presetMatched = !context.isVideo
            case "hdr":
                presetMatched = context.metadata?.transfer?.isHDR == true
            case "has-audio":
                presetMatched = context.metadata?.audioTracks?.isEmpty == false
            case "has-moments":
                presetMatched = context.momentsCount > 0
            case "has-location":
                presetMatched = MediaPlaces.Coordinate(context.metadata) != nil
            case "too-short":
                presetMatched = context.metadata?.flags.contains(.tooShort) == true
            default:
                let named: LibraryFilter?
                if let exact = context.namedLibraryFilters[trimmed] {
                    named = exact
                } else if let matchedKey = context.namedLibraryFilters.keys.sorted().first(where: { $0.lowercased() == normalized }) {
                    named = context.namedLibraryFilters[matchedKey]
                } else {
                    named = nil
                }
                guard let named else {
                    return .missing(summary: summary, field: fieldName)
                }
                presetMatched = named.matches(name: context.filename, isVideo: context.isVideo, mark: context.mark)
            }
            if !presetMatched {
                return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
            }
        }

        let baseFilter = LibraryFilter(
            search: spec.search ?? "",
            kind: spec.kind ?? .all,
            mark: spec.mark
        )
        if !baseFilter.matches(name: context.filename, isVideo: context.isVideo, mark: context.mark) {
            return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
        }

        if let hasAudio = spec.hasAudio {
            if context.isVideo {
                guard let tracks = context.metadata?.audioTracks else {
                    return .missing(summary: summary, field: fieldName)
                }
                if (!tracks.isEmpty) != hasAudio {
                    return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
                }
            } else if hasAudio {
                return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
            }
        }

        if let hdr = spec.hdr {
            let isHDR = context.metadata?.transfer?.isHDR == true
            if isHDR != hdr {
                return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
            }
        }

        if let hasLocation = spec.hasLocation {
            let located = MediaPlaces.Coordinate(context.metadata) != nil
            if located != hasLocation {
                return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
            }
        }

        if spec.orientation != nil || spec.minSeconds != nil || spec.maxSeconds != nil ||
            spec.flag != nil || spec.moments != nil {
            guard let groupingFilter = try? MediaGrouping.Filter(
                orientation: spec.orientation,
                minSeconds: spec.minSeconds,
                maxSeconds: spec.maxSeconds,
                hasAudio: false,
                hdr: false,
                hasLocation: false,
                flag: spec.flag,
                moments: spec.moments
            ) else {
                return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "invalid")
            }
            let effectiveInterest: ClipInterest?
            if let existing = context.clipInterest {
                effectiveInterest = existing
            } else if context.momentsCount > 0 {
                effectiveInterest = ClipInterest(interest: 0.5, momentCount: context.momentsCount, interestingSeconds: 0, reasons: [])
            } else {
                effectiveInterest = nil
            }
            let item = MediaGrouping.Item(url: context.url, metadata: context.metadata, interest: effectiveInterest)
            if !groupingFilter.matches(item) {
                return .leaf(matched: false, summary: summary, field: fieldName, observedValue: "false")
            }
        }

        return .leaf(matched: true, summary: summary, field: fieldName, observedValue: "true")
    }

    public static func parseTokenList(
        _ raw: String,
        normalizeExtensions: Bool,
        maxCount: Int = 64
    ) -> [String] {
        let limit = max(0, maxCount)
        guard limit > 0 else { return [] }
        let separators = CharacterSet(charactersIn: ",;\r\n")
        var result: [String] = []
        var seen: Set<String> = []
        for part in raw.components(separatedBy: separators) {
            let token = normalizeExtensions
                ? Self.normalizeExtension(part)
                : part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            let dedupeKey = normalizeExtensions ? token : token.lowercased()
            guard seen.insert(dedupeKey).inserted else { continue }
            result.append(token)
            if result.count >= limit { break }
        }
        return result
    }

    package static func normalizeExtension(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return String(trimmed.drop(while: { $0 == "." }))
    }

    package static func canonicalVideoCodec(_ raw: String) -> String {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        switch normalized {
        case "h264", "h.264", "h-264", "avc", "avc1":
            return "h264"
        case "hevc", "h265", "h.265", "h-265", "hvc1", "hev1":
            return "hevc"
        case "hevc-10bit", "hevc10", "hevc-10", "h265-10bit":
            return "hevc-10bit"
        case "prores-422", "prores422", "apcn":
            return "prores-422"
        case "prores-422-hq", "prores422hq", "prores422-hq", "apch":
            return "prores-422-hq"
        case "prores-4444", "prores4444", "prores-4444-xq", "prores4444xq", "ap4h", "ap4x":
            return "prores-4444"
        case "prores-422-lt", "prores422lt", "apcs":
            return "prores-422-lt"
        case "prores-422-proxy", "prores422proxy", "apco":
            return "prores-422-proxy"
        default:
            return normalized
        }
    }

    package static func videoCodecMatches(observedCanonical: String, target: String) -> Bool {
        let rawTarget = target
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        if rawTarget == "prores" {
            return observedCanonical == "prores" || observedCanonical.hasPrefix("prores-")
        }
        if rawTarget == "hevc" || rawTarget == "h265" || rawTarget == "h.265" || rawTarget == "h-265" {
            return observedCanonical == "hevc" || observedCanonical == "hevc-10bit"
        }
        if rawTarget == "h264" || rawTarget == "h.264" || rawTarget == "h-264" || rawTarget == "avc" {
            return observedCanonical == "h264"
        }
        return observedCanonical == canonicalVideoCodec(rawTarget)
    }

    package static func gradeHasStyle(_ grade: Grade) -> Bool {
        grade.look != nil ||
            grade.unresolvedCreativeStyle != nil ||
            grade.technicalLook != nil ||
            grade.unresolvedTechnicalStyle != nil ||
            grade.styleLayers.contains(where: \.enabled)
    }

    package static func gradeHasCrop(_ grade: Grade) -> Bool {
        grade.crop != .original || grade.cropRectangle != nil || !grade.geometry.isIdentity
    }

    package static func gradeHasSmartMask(_ grade: Grade) -> Bool {
        grade.styleLayers.contains(where: { $0.mask == .smart || $0.smartMask != nil })
    }

    package static func gradeIsEdited(_ grade: Grade, context: WorkflowMediaContext) -> Bool {
        gradeHasStyle(grade) ||
            gradeHasCrop(grade) ||
            grade.timeline.hasEdits ||
            !grade.retouch.isEmpty ||
            !grade.retouchOperations.isEmpty ||
            gradeHasSmartMask(grade) ||
            grade.input != context.effectiveBaselineInput ||
            grade.rendering != .standard ||
            grade.strength != 1 ||
            grade.customCropRatio != nil ||
            !grade.cropVariants.isEmpty ||
            grade.picture != PictureAdjustments() ||
            grade.audio != AudioEdits() ||
            grade.autoMode != context.effectiveBaselineAutoMode ||
            grade.autoBias != nil ||
            grade.shotMatch != nil ||
            !grade.styleLayers.isEmpty ||
            !grade.textOverlays.isEmpty ||
            !grade.stabilisation.isDefault ||
            !grade.clipMotion.isNeutral ||
            !grade.videoFX.isEmpty ||
            !grade.shotGrades.isEmpty ||
            grade.reelCover != nil
    }
}

// MARK: - WorkflowCondition & Evaluation

public struct WorkflowConditionEvaluation: Codable, Equatable, Sendable {
    public let matched: Bool
    public let summary: String
    public let field: String?
    public let observedValue: String?
    public let missingValue: Bool
    public let children: [WorkflowConditionEvaluation]

    public init(
        matched: Bool,
        summary: String,
        field: String? = nil,
        observedValue: String? = nil,
        missingValue: Bool = false,
        children: [WorkflowConditionEvaluation] = []
    ) {
        self.matched = matched
        self.summary = summary
        self.field = field
        self.observedValue = observedValue
        self.missingValue = missingValue
        self.children = children
    }

    package static func leaf(
        matched: Bool,
        summary: String,
        field: String,
        observedValue: String?
    ) -> Self {
        Self(
            matched: matched,
            summary: summary,
            field: field,
            observedValue: observedValue,
            missingValue: false,
            children: []
        )
    }

    package static func missing(summary: String, field: String) -> Self {
        Self(
            matched: false,
            summary: summary,
            field: field,
            observedValue: nil,
            missingValue: true,
            children: []
        )
    }
}

public indirect enum WorkflowCondition: Codable, Equatable, Sendable {
    public static let maxDepth = 16
    public static let maxPredicates = 128

    case all([WorkflowCondition])
    case any([WorkflowCondition])
    case not(WorkflowCondition)
    case predicate(WorkflowPredicate)

    private enum Kind: String, Codable {
        case all, any, not, predicate
    }

    private enum CodingKeys: String, CodingKey {
        case kind, conditions, condition, predicate
    }

    public init(from decoder: Decoder) throws {
        var predicateCount = 0
        self = try Self.decodeBounded(from: decoder, depth: 1, predicateCount: &predicateCount)
    }

    private static func decodeBounded(
        from decoder: Decoder,
        depth: Int,
        predicateCount: inout Int
    ) throws -> WorkflowCondition {
        guard depth <= Self.maxDepth else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Workflow condition exceeds maximum nesting depth of \(Self.maxDepth)."
            ))
        }
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let allowed: Set<String> = switch kind {
        case .all, .any: ["kind", "conditions"]
        case .not: ["kind", "condition"]
        case .predicate: ["kind", "predicate"]
        }
        try rejectUnknownWorkflowKeys(in: raw, allowed: allowed, context: "workflow condition")

        switch kind {
        case .all:
            var list = try container.nestedUnkeyedContainer(forKey: .conditions)
            var children: [WorkflowCondition] = []
            while !list.isAtEnd {
                let childDecoder = try list.superDecoder()
                children.append(try decodeBounded(from: childDecoder, depth: depth + 1, predicateCount: &predicateCount))
            }
            return .all(children)
        case .any:
            var list = try container.nestedUnkeyedContainer(forKey: .conditions)
            var children: [WorkflowCondition] = []
            while !list.isAtEnd {
                let childDecoder = try list.superDecoder()
                children.append(try decodeBounded(from: childDecoder, depth: depth + 1, predicateCount: &predicateCount))
            }
            return .any(children)
        case .not:
            let childDecoder = try container.superDecoder(forKey: .condition)
            let inner = try decodeBounded(from: childDecoder, depth: depth + 1, predicateCount: &predicateCount)
            return .not(inner)
        case .predicate:
            predicateCount += 1
            guard predicateCount <= Self.maxPredicates else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Workflow condition exceeds maximum of \(Self.maxPredicates) predicates."
                ))
            }
            return .predicate(try container.decode(WorkflowPredicate.self, forKey: .predicate))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .all(let children):
            try container.encode(Kind.all, forKey: .kind)
            try container.encode(children, forKey: .conditions)
        case .any(let children):
            try container.encode(Kind.any, forKey: .kind)
            try container.encode(children, forKey: .conditions)
        case .not(let inner):
            try container.encode(Kind.not, forKey: .kind)
            try container.encode(inner, forKey: .condition)
        case .predicate(let predicate):
            try container.encode(Kind.predicate, forKey: .kind)
            try container.encode(predicate, forKey: .predicate)
        }
    }

    public var maxSubtreeDepth: Int {
        switch self {
        case .predicate:
            return 1
        case .not(let inner):
            return 1 + inner.maxSubtreeDepth
        case .all(let children), .any(let children):
            return 1 + (children.map(\.maxSubtreeDepth).max() ?? 0)
        }
    }

    public func canWrapInNot(atDepth depth: Int) -> Bool {
        depth >= 1 && depth + maxSubtreeDepth <= Self.maxDepth
    }

    public func validate() throws {
        var predicateCount = 0
        try validateBounded(depth: 1, predicateCount: &predicateCount)
    }

    private func validateBounded(depth: Int, predicateCount: inout Int) throws {
        guard depth <= Self.maxDepth else {
            throw LuttyError.message("Workflow condition exceeds maximum nesting depth of \(Self.maxDepth).")
        }
        switch self {
        case .all(let children):
            guard !children.isEmpty else {
                throw LuttyError.message("An 'all' workflow condition must contain at least one subcondition.")
            }
            for child in children {
                try child.validateBounded(depth: depth + 1, predicateCount: &predicateCount)
            }
        case .any(let children):
            guard !children.isEmpty else {
                throw LuttyError.message("An 'any' workflow condition must contain at least one subcondition.")
            }
            for child in children {
                try child.validateBounded(depth: depth + 1, predicateCount: &predicateCount)
            }
        case .not(let inner):
            try inner.validateBounded(depth: depth + 1, predicateCount: &predicateCount)
        case .predicate(let predicate):
            predicateCount += 1
            guard predicateCount <= Self.maxPredicates else {
                throw LuttyError.message("Workflow condition exceeds maximum of \(Self.maxPredicates) predicates.")
            }
            try predicate.validate()
        }
    }

    public static let allGroupHeader = "Match all of these"
    public static let anyGroupHeader = "Match any of these"
    public static let noneGroupHeader = "Match none of these"

    public var groupHeader: String? {
        switch self {
        case .all: Self.allGroupHeader
        case .any: Self.anyGroupHeader
        case .not: Self.noneGroupHeader
        case .predicate: nil
        }
    }

    public var containsAnalysisDependentPredicate: Bool {
        switch self {
        case .predicate(let predicate): predicate.needsAnalysis
        case .not(let inner): inner.containsAnalysisDependentPredicate
        case .all(let children), .any(let children): children.contains(where: \.containsAnalysisDependentPredicate)
        }
    }

    /// Plain-English sentence shared by the App inspector, canvas cards, and CLI (`UX-241`).
    public var sentence: String {
        switch self {
        case .all(let children):
            if children.count == 1 { return children[0].sentence }
            let parts = children.map { child in
                if case .any = child { return "(\(child.sentence))" }
                return child.sentence
            }
            return parts.joined(separator: " and ")
        case .any(let children):
            if children.count == 1 { return children[0].sentence }
            let parts = children.map { child in
                if case .all = child { return "(\(child.sentence))" }
                return child.sentence
            }
            return parts.joined(separator: " or ")
        case .not(let inner):
            return "not (\(inner.sentence))"
        case .predicate(let predicate):
            return predicate.sentence
        }
    }

    public var summary: String { sentence }

    /// Ordered, deduplicated concise observed facts for the predicates in this condition.
    public func observedFactSummaries(for context: WorkflowMediaContext) -> [String] {
        var facts: [String] = []
        func collect(_ node: WorkflowCondition) {
            switch node {
            case .predicate(let predicate):
                if let fact = predicate.observedFactText(in: context), !fact.isEmpty, !facts.contains(fact) {
                    facts.append(fact)
                }
            case .not(let inner):
                collect(inner)
            case .all(let children), .any(let children):
                for child in children { collect(child) }
            }
        }
        collect(self)
        return facts
    }

    /// Live current-file evaluation readout (`UX-241`):
    /// e.g. `"This file: Landscape · 2:14 → False (goes to the False branch)"`.
    public func liveEvaluationSummary(
        for context: WorkflowMediaContext,
        trueOutcome: String = "True (goes to the True branch)",
        falseOutcome: String = "False (goes to the False branch)"
    ) -> String {
        let evaluation = evaluate(against: context)
        let facts = observedFactSummaries(for: context)
        let subject = facts.isEmpty ? context.filename : facts.joined(separator: " · ")
        let outcome = evaluation.matched ? trueOutcome : falseOutcome
        return "This file: \(subject) → \(outcome)"
    }

    public func evaluate(against context: WorkflowMediaContext) -> WorkflowConditionEvaluation {
        switch self {
        case .all(let children):
            let results = children.map { $0.evaluate(against: context) }
            let matched = !results.isEmpty && results.allSatisfy(\.matched)
            return WorkflowConditionEvaluation(
                matched: matched,
                summary: summary,
                field: nil,
                observedValue: nil,
                missingValue: results.contains(where: \.missingValue),
                children: results
            )
        case .any(let children):
            let results = children.map { $0.evaluate(against: context) }
            let matched = results.contains(where: \.matched)
            return WorkflowConditionEvaluation(
                matched: matched,
                summary: summary,
                field: nil,
                observedValue: nil,
                missingValue: !matched && results.contains(where: \.missingValue),
                children: results
            )
        case .not(let inner):
            let result = inner.evaluate(against: context)
            return WorkflowConditionEvaluation(
                matched: !result.matched,
                summary: summary,
                field: nil,
                observedValue: nil,
                missingValue: result.missingValue,
                children: [result]
            )
        case .predicate(let predicate):
            return predicate.evaluate(against: context)
        }
    }
}
