import Foundation
import os

/// Frozen per-item metadata used to resolve text overlay tokens at render time.
///
/// Built from capture metadata (`MediaMetadata`), saved place names (`MediaPlaces.SavedNames`) and
/// the item's 1-based position in the active library order. Carried transiently on `Grade` during
/// preview and export, and persisted only inside queued CLI export recipes so retries are deterministic.
public struct TextTokenContext: Codable, Hashable, Sendable {
    public var fileName: String?
    public var captureDate: Date?
    public var captureUTCOffsetSeconds: Int?
    public var fallbackTimeZoneSeconds: Int
    public var savedPlaceName: String?
    public var camera: String?
    public var index: Int?
    public var title: String?

    public init(
        fileName: String? = nil,
        captureDate: Date? = nil,
        captureUTCOffsetSeconds: Int? = nil,
        fallbackTimeZoneSeconds: Int? = nil,
        savedPlaceName: String? = nil,
        camera: String? = nil,
        index: Int? = nil,
        title: String? = nil
    ) {
        self.fileName = Self.nonEmpty(fileName)
        self.captureDate = captureDate
        self.captureUTCOffsetSeconds = captureUTCOffsetSeconds
        self.fallbackTimeZoneSeconds = fallbackTimeZoneSeconds
            ?? (captureDate.map { TimeZone.current.secondsFromGMT(for: $0) } ?? TimeZone.current.secondsFromGMT())
        self.savedPlaceName = Self.nonEmpty(savedPlaceName)
        self.camera = Self.nonEmpty(camera)
        self.index = index.flatMap { $0 >= 1 ? $0 : nil }
        self.title = Self.nonEmpty(title)
    }

    public init(
        source: URL,
        metadata: MediaMetadata?,
        savedPlaces: MediaPlaces.SavedNames? = nil,
        index: Int? = nil,
        fallbackTimeZone: TimeZone = .current,
        title: String? = nil
    ) {
        let stem = source.deletingPathExtension().lastPathComponent
        self.fileName = Self.nonEmpty(stem)
        let captured = metadata?.captureDate
        self.captureDate = captured
        self.captureUTCOffsetSeconds = metadata?.utcOffsetSeconds
        self.fallbackTimeZoneSeconds = captured.map { fallbackTimeZone.secondsFromGMT(for: $0) }
            ?? fallbackTimeZone.secondsFromGMT()
        let place = MediaPlaces.Coordinate(metadata).flatMap { savedPlaces?.nearestName(for: $0) }
        self.savedPlaceName = Self.nonEmpty(place)
        self.camera = Self.nonEmpty(AutoBiasCameraIdentity(metadata: metadata)?.displayName)
        self.index = index.flatMap { $0 >= 1 ? $0 : nil }
        self.title = Self.nonEmpty(title)
    }

    var effectiveTimeZone: TimeZone {
        if let captureUTCOffsetSeconds, let zone = TimeZone(secondsFromGMT: captureUTCOffsetSeconds) {
            return zone
        }
        return TimeZone(secondsFromGMT: fallbackTimeZoneSeconds) ?? TimeZone(secondsFromGMT: 0)!
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Token parsing and resolution for text overlays, titles and watermarks.
///
/// Supported tokens: `{date}`, `{date:<pattern>}`, `{time}`, `{time:<pattern>}`, `{place}`,
/// `{name}`, `{camera}` and `{index}`. Literal braces are escaped as `{{` and `}}`.
public enum TextTokens {
    public static let maxPatternLength = 64
    public static let defaultDatePattern = "yyyy-MM-dd"
    public static let defaultTimePattern = "HH:mm"

    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case date, time, place, name, camera, index, title
    }

    public enum Issue: Hashable, Codable, Sendable {
        case unknown(String)
        case empty(Kind, raw: String)

        public var raw: String {
            switch self {
            case .unknown(let raw), .empty(_, let raw): raw
            }
        }

        public var message: String {
            switch self {
            case .unknown(let raw):
                return "Unknown token \(raw)"
            case .empty(let kind, let raw):
                switch kind {
                case .date: return "No capture date for \(raw)"
                case .time: return "No capture time for \(raw)"
                case .place: return "No saved place name for \(raw)"
                case .name: return "No file name for \(raw)"
                case .camera: return "No camera metadata for \(raw)"
                case .index: return "No library index for \(raw)"
                case .title: return "No title for \(raw)"
                }
            }
        }

        private enum CodingKeys: String, CodingKey {
            case kind, token, raw
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try values.decode(String.self, forKey: .kind)
            let raw = try values.decode(String.self, forKey: .raw)
            switch kind {
            case "unknown":
                self = .unknown(raw)
            case "empty":
                let token = try values.decode(Kind.self, forKey: .token)
                self = .empty(token, raw: raw)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .kind, in: values,
                    debugDescription: "Unknown text token issue kind \(kind)."
                )
            }
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .unknown(let raw):
                try values.encode("unknown", forKey: .kind)
                try values.encode(raw, forKey: .raw)
            case .empty(let token, let raw):
                try values.encode("empty", forKey: .kind)
                try values.encode(token, forKey: .token)
                try values.encode(raw, forKey: .raw)
            }
        }
    }

    public struct Resolution: Hashable, Sendable {
        public let text: String
        public let issues: [Issue]

        public var hasIssues: Bool { !issues.isEmpty }

        public init(text: String, issues: [Issue]) {
            self.text = text
            self.issues = issues
        }
    }

    /// True when `template` contains at least one unescaped `{...}` token expression (valid or unknown).
    public static func containsTokens(_ template: String) -> Bool {
        guard template.contains("{") else { return false }
        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            let next = template.index(after: index)
            if ch == "{" {
                if next < template.endIndex, template[next] == "{" {
                    index = template.index(after: next)
                    continue
                }
                if findClosingBrace(in: template, from: next) != nil {
                    return true
                }
                index = next
            } else if ch == "}", next < template.endIndex, template[next] == "}" {
                index = template.index(after: next)
            } else {
                index = next
            }
        }
        return false
    }

    /// Resolves every token and brace escape in `template` against `context`.
    public static func resolve(_ template: String, in context: TextTokenContext?) -> Resolution {
        guard template.contains("{") || template.contains("}") else {
            return Resolution(text: template, issues: [])
        }
        let parts = pieces(of: template, in: context)
        return Resolution(text: parts.map(\.text).joined(), issues: parts.compactMap(\.issue))
    }

    /// A stretch of a template: plain words, or one token.
    struct Piece: Equatable {
        /// As written in the template, with any doubled braces.
        let source: String
        /// As drawn. A token with nothing to show, or one that isn't known, draws nothing.
        let text: String
        let isToken: Bool
        let issue: Issue?
    }

    /// Splits `template` into plain words and tokens, in order. The sources joined together are the template.
    static func pieces(of template: String, in context: TextTokenContext?) -> [Piece] {
        var pieces: [Piece] = []
        var source = ""
        var words = ""
        func endWords() {
            guard !source.isEmpty else { return }
            pieces.append(Piece(source: source, text: words, isToken: false, issue: nil))
            source = ""
            words = ""
        }
        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            let next = template.index(after: index)
            if ch == "{" || ch == "}", next < template.endIndex, template[next] == ch {
                source.append(ch)
                source.append(ch)
                words.append(ch)
                index = template.index(after: next)
            } else if ch == "{", let close = findClosingBrace(in: template, from: next) {
                endWords()
                let raw = String(template[index...close])
                var text = ""
                var issues: [Issue] = []
                evaluateToken(inner: template[next..<close], raw: raw, in: context, into: &text, issues: &issues)
                pieces.append(Piece(source: raw, text: text, isToken: true, issue: issues.first))
                index = template.index(after: close)
            } else {
                source.append(ch)
                words.append(ch)
                index = next
            }
        }
        endWords()
        return pieces
    }

    /// `text` as a template that draws exactly `text`, with its braces doubled.
    public static func escaped(_ text: String) -> String {
        guard text.contains("{") || text.contains("}") else { return text }
        var template = ""
        for ch in text {
            template.append(ch)
            if ch == "{" || ch == "}" { template.append(ch) }
        }
        return template
    }

    /// Finds the closing `}` for a token starting after `{`, stopping on a newline or another `{`.
    private static func findClosingBrace(in template: String, from start: String.Index) -> String.Index? {
        var cursor = start
        while cursor < template.endIndex {
            let ch = template[cursor]
            if ch == "}" { return cursor }
            if ch == "{" || ch.isNewline { return nil }
            cursor = template.index(after: cursor)
        }
        return nil
    }

    private static func evaluateToken(
        inner: Substring,
        raw: String,
        in context: TextTokenContext?,
        into output: inout String,
        issues: inout [Issue]
    ) {
        guard !inner.isEmpty else {
            issues.append(.unknown(raw))
            return
        }
        let name: Substring
        let pattern: Substring?
        if let colon = inner.firstIndex(of: ":") {
            name = inner[..<colon]
            pattern = inner[inner.index(after: colon)...]
        } else {
            name = inner
            pattern = nil
        }
        guard let kind = Kind(rawValue: String(name)) else {
            issues.append(.unknown(raw))
            return
        }
        if let pattern {
            guard kind == .date || kind == .time, isValidPattern(pattern) else {
                issues.append(.unknown(raw))
                return
            }
        }

        switch kind {
        case .date:
            guard let context, let date = context.captureDate else {
                issues.append(.empty(.date, raw: raw))
                return
            }
            let format = pattern.map(String.init) ?? defaultDatePattern
            let formatted = formatDate(date, format: format, timeZone: context.effectiveTimeZone)
            if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(.unknown(raw))
                return
            }
            output.append(formatted)
        case .time:
            guard let context, let date = context.captureDate else {
                issues.append(.empty(.time, raw: raw))
                return
            }
            let format = pattern.map(String.init) ?? defaultTimePattern
            let formatted = formatDate(date, format: format, timeZone: context.effectiveTimeZone)
            if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(.unknown(raw))
                return
            }
            output.append(formatted)
        case .place:
            guard let place = context?.savedPlaceName, !place.isEmpty else {
                issues.append(.empty(.place, raw: raw))
                return
            }
            output.append(place)
        case .name:
            guard let name = context?.fileName, !name.isEmpty else {
                issues.append(.empty(.name, raw: raw))
                return
            }
            output.append(name)
        case .camera:
            guard let camera = context?.camera, !camera.isEmpty else {
                issues.append(.empty(.camera, raw: raw))
                return
            }
            output.append(camera)
        case .index:
            guard let idx = context?.index, idx >= 1 else {
                issues.append(.empty(.index, raw: raw))
                return
            }
            output.append(String(idx))
        case .title:
            guard let title = context?.title, !title.isEmpty else {
                issues.append(.empty(.title, raw: raw))
                return
            }
            output.append(title)
        }
    }

    private static let validFieldSymbols: Set<Unicode.Scalar> = Set(
        "GyYuUrQqMLwWdDFgEecabBhHKkjJCmsSAzZOvVXx".unicodeScalars
    )

    private struct FormatterKey: Hashable, Sendable {
        let format: String
        let offsetSeconds: Int
    }

    private struct CachedFormatter: @unchecked Sendable {
        let value: DateFormatter
    }

    private static let maxCachedFormatters = 64
    private static let formatterCache = OSAllocatedUnfairLock(initialState: [FormatterKey: CachedFormatter]())

    private static func isValidPattern(_ pattern: Substring) -> Bool {
        guard !pattern.isEmpty, pattern.count <= maxPatternLength else { return false }
        guard !pattern.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        var inQuotes = false
        var hasFieldSymbol = false
        let scalars = pattern.unicodeScalars
        var cursor = scalars.startIndex
        while cursor < scalars.endIndex {
            let scalar = scalars[cursor]
            let next = scalars.index(after: cursor)
            if scalar == "'" {
                if next < scalars.endIndex, scalars[next] == "'" {
                    cursor = scalars.index(after: next)
                    continue
                }
                inQuotes.toggle()
                cursor = next
                continue
            }
            if !inQuotes {
                let isASCIILetter = (scalar.value >= 0x41 && scalar.value <= 0x5A)
                    || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                if isASCIILetter {
                    guard validFieldSymbols.contains(scalar) else { return false }
                    hasFieldSymbol = true
                }
            }
            cursor = next
        }
        return !inQuotes && hasFieldSymbol
    }

    private static func formatDate(_ date: Date, format: String, timeZone: TimeZone) -> String {
        let key = FormatterKey(format: format, offsetSeconds: timeZone.secondsFromGMT(for: date))
        return formatterCache.withLock { cache in
            if let existing = cache[key] {
                return existing.value.string(from: date)
            }
            if cache.count >= maxCachedFormatters {
                cache.removeAll(keepingCapacity: true)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            cache[key] = CachedFormatter(value: formatter)
            return formatter.string(from: date)
        }
    }
}
