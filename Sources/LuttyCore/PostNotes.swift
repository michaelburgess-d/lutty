import Foundation

/// Live Instagram caption and alt-text counters and limit checks (plan 88).
public struct InstagramCaptionMetrics: Equatable, Codable, Sendable {
    public static let captionLimit = 2200
    public static let foldThreshold = 125
    public static let recommendedHashtagLimit = 5
    public static let hardHashtagLimit = 30
    public static let recommendedAltTextLimit = 100
    public static let altTextLimit = 1000

    public let characterCount: Int
    public let remainingCharacters: Int
    public let exceedsCaptionLimit: Bool
    public let hashtagCount: Int
    public let exceedsHashtagGuidance: Bool
    public let exceedsRecommendedHashtags: Bool
    public let foldsBeforeEnd: Bool
    public let altTextCount: Int
    public let exceedsRecommendedAltText: Bool
    public let exceedsAltTextLimit: Bool

    public init(caption: String, altText: String) {
        let charCount = caption.count
        let altCount = altText.count
        let tags = Self.countHashtags(in: caption)
        let folds = charCount > Self.foldThreshold || caption.prefix(Self.foldThreshold).contains(where: \.isNewline)

        self.characterCount = charCount
        self.remainingCharacters = Self.captionLimit - charCount
        self.exceedsCaptionLimit = charCount > Self.captionLimit
        self.hashtagCount = tags
        self.exceedsHashtagGuidance = tags > Self.hardHashtagLimit
        self.exceedsRecommendedHashtags = tags > Self.recommendedHashtagLimit
        self.foldsBeforeEnd = folds
        self.altTextCount = altCount
        self.exceedsRecommendedAltText = altCount > Self.recommendedAltTextLimit
        self.exceedsAltTextLimit = altCount > Self.altTextLimit
    }

    /// Counts valid `#tag` tokens preceded by start, whitespace, symbol, or non-`#` punctuation,
    /// followed by `1+` Unicode letter, number, or underscore characters.
    public static func countHashtags(in text: String) -> Int {
        var count = 0
        var index = text.startIndex
        var previousAllowsStart = true

        while index < text.endIndex {
            let ch = text[index]
            if ch == "#", previousAllowsStart {
                var scan = text.index(after: index)
                var tagLength = 0
                while scan < text.endIndex, Self.isHashtagBodyCharacter(text[scan]) {
                    tagLength += 1
                    scan = text.index(after: scan)
                }
                if tagLength > 0 {
                    count += 1
                    index = scan
                    previousAllowsStart = false
                    continue
                }
            }
            previousAllowsStart = ch != "#" && (ch.isWhitespace || ch.isPunctuation || ch.isSymbol)
            index = text.index(after: index)
        }
        return count
    }

    private static func isHashtagBodyCharacter(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter || ch.isNumber
    }
}

/// Per-item Instagram caption and alt-text notes, stored separately from visual `Grade` edits (plan 88).
public struct PostNotes: Equatable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var caption: String
    public var altText: String

    public init(caption: String = "", altText: String = "") {
        self.caption = caption
        self.altText = altText
    }

    private enum CodingKeys: String, CodingKey {
        case caption, altText
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        caption = try container.decodeIfPresent(String.self, forKey: .caption) ?? ""
        altText = try container.decodeIfPresent(String.self, forKey: .altText) ?? ""
    }

    public var isEmpty: Bool {
        caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var metrics: InstagramCaptionMetrics {
        InstagramCaptionMetrics(caption: caption, altText: altText)
    }

    /// Privacy-redacted description: never emits raw user caption or alt-text text.
    public var description: String {
        "PostNotes(captionChars: \(caption.count), altTextChars: \(altText.count))"
    }

    /// Privacy-redacted debug description: never emits raw user caption or alt-text text.
    public var debugDescription: String {
        description
    }

    /// Formats the `.txt` sidecar content, or returns `nil` when both fields are empty.
    public func sidecarText() -> String? {
        let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlt = altText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCaption.isEmpty && trimmedAlt.isEmpty {
            return nil
        }
        if !trimmedCaption.isEmpty && !trimmedAlt.isEmpty {
            return "\(trimmedCaption)\n\nAlt text: \(trimmedAlt)\n"
        }
        if !trimmedCaption.isEmpty {
            return "\(trimmedCaption)\n"
        }
        return "Alt text: \(trimmedAlt)\n"
    }

    /// Formats a combined Carousel `.txt` sidecar using one caption and per-slide alt texts.
    public static func carouselSidecarText(caption: String, slideAltTexts: [(index: Int, altText: String)]) -> String? {
        let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let slides = slideAltTexts.compactMap { entry -> String? in
            let trimmed = entry.altText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : "Slide \(entry.index): \(trimmed)"
        }
        if trimmedCaption.isEmpty && slides.isEmpty {
            return nil
        }
        if !trimmedCaption.isEmpty && !slides.isEmpty {
            return "\(trimmedCaption)\n\n\(slides.joined(separator: "\n"))\n"
        }
        if !trimmedCaption.isEmpty {
            return "\(trimmedCaption)\n"
        }
        return "\(slides.joined(separator: "\n"))\n"
    }

    /// Allocates a collision-safe `<stem>.txt` destination beside `mediaDestination`.
    public static func sidecarDestination(for mediaDestination: URL, reserving existing: [URL] = []) -> URL {
        var names = ExportNames(reserving: existing)
        let stem = mediaDestination.deletingPathExtension().lastPathComponent
        let directory = mediaDestination.deletingLastPathComponent()
        return names.allocate(directory.appending(path: "\(stem).txt"))
    }

    /// Atomically writes a `.txt` sidecar beside `mediaDestination` when `notes` is non-empty.
    @discardableResult
    public static func writeSidecar(
        _ notes: PostNotes,
        beside mediaDestination: URL,
        reserving existing: [URL] = []
    ) throws -> URL? {
        guard let text = notes.sidecarText() else { return nil }
        return try writeSidecar(text: text, beside: mediaDestination, reserving: existing)
    }

    /// Atomically writes `text` as a UTF-8 `.txt` sidecar beside `destination` (or at a collision-safe `.txt` path
    /// when `destination` already ends in `.txt`). Returns `nil` and writes nothing when `text` is empty.
    @discardableResult
    public static func writeSidecar(
        text: String,
        beside destination: URL,
        reserving existing: [URL] = []
    ) throws -> URL? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let target: URL
        if destination.pathExtension.lowercased() == "txt" {
            var names = ExportNames(reserving: existing)
            target = names.allocate(destination)
        } else {
            target = sidecarDestination(for: destination, reserving: existing)
        }
        let parentDir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let staging = try ExportStaging(beside: target, prefix: ".lutty-notes-")
        defer { staging.finish() }
        let staged = staging.url.appending(path: "notes.txt")
        try staging.requireUnused(staged)
        try Data(text.utf8).write(to: staged, options: .withoutOverwriting)
        try staging.recordWritten(staged)
        try staging.publish(staged, to: target)
        return target
    }
}
