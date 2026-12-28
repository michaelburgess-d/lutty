import Foundation

/// One chapter marker in exported video time, shared across Composite, Clips, and export pipelines.
public struct ExportChapter: Codable, Equatable, Hashable, Sendable {
    public var seconds: Double
    public var title: String

    public init(seconds: Double, title: String) {
        self.seconds = seconds
        self.title = title
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxSeconds: Double = 359_999_999

    /// Whole seconds rounded down (`0` for negative or non-finite values).
    public static func wholeSeconds(_ seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(min(maxSeconds, seconds).rounded(.down))
    }

    /// Formats whole seconds as `m:ss`, switching to `h:mm:ss` from one hour onward.
    public static func formatTime(_ wholeSeconds: Int) -> String {
        let clamped = max(0, wholeSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", locale: posixLocale, hours, minutes, secs)
        }
        return String(format: "%d:%02d", locale: posixLocale, minutes, secs)
    }

    /// Formats `seconds` rounded down to whole seconds as `m:ss` or `h:mm:ss`.
    public static func formatTimestamp(_ seconds: Double) -> String {
        formatTime(wholeSeconds(seconds))
    }

    /// Collapses newlines, control characters, and runs of whitespace into single spaces, returning `nil` if empty.
    public static func cleanedTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var cleaned = ""
        var previousSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !previousSpace, !cleaned.isEmpty {
                    cleaned.append(" ")
                    previousSpace = true
                }
            } else {
                cleaned.unicodeScalars.append(scalar)
                previousSpace = false
            }
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Returns a trimmed single-line title, falling back to `"Chapter"` if empty.
    public static func singleLineTitle(_ raw: String) -> String {
        cleanedTitle(raw) ?? "Chapter"
    }

    /// Timestamp formatted as `m:ss` or `h:mm:ss` (whole seconds rounded down).
    public var formattedTimestamp: String {
        Self.formatTimestamp(seconds)
    }

    /// Single-line chapter entry formatted as `m:ss Title` (or `h:mm:ss Title` from one hour).
    public var formattedLine: String {
        "\(formattedTimestamp) \(Self.singleLineTitle(title))"
    }

    /// Formats chapters as one `m:ss Title` per line (`h:mm:ss` from one hour).
    public static func formattedList(_ chapters: [ExportChapter]) -> String {
        chapters.map(\.formattedLine).joined(separator: "\n")
    }
}
