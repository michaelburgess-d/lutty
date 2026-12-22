import Foundation

/// Turns a shortcut as drawn ("⇧⌘B") into words VoiceOver reads the same way every time ("Shift Command B").
package enum SpokenShortcut {
    private static let modifiers: [Character: String] = [
        "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command",
    ]

    private static let keys: [Character: String] = [
        "↩": "Return", "⏎": "Return", "⌤": "Enter", "⎋": "Escape", "⇥": "Tab", "⌫": "Delete", "⌦": "Forward Delete",
        "␣": "Space", "←": "Left Arrow", "→": "Right Arrow", "↑": "Up Arrow", "↓": "Down Arrow",
        "↖": "Home", "↘": "End", "⇞": "Page Up", "⇟": "Page Down",
        ",": "Comma", ".": "Full Stop", "/": "Slash", "\\": "Backslash", "?": "Question Mark", ";": "Semicolon",
        ":": "Colon", "'": "Quote", "\"": "Double Quote", "[": "Left Bracket", "]": "Right Bracket",
        "{": "Left Brace", "}": "Right Brace", "-": "Minus", "–": "Minus", "=": "Equals", "+": "Plus", "`": "Backtick",
        "~": "Tilde", "<": "Less Than", ">": "Greater Than",
    ]

    /// The words for a displayed shortcut, or nil when there is nothing to say.
    package static func words(for display: String) -> String? {
        var words: [String] = []
        var rest = Substring(display.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = rest.first, let name = modifiers[first] {
            words.append(name)
            rest = rest.dropFirst()
        }
        let key = rest.trimmingCharacters(in: .whitespaces)
        if key.count == 1, let only = key.first {
            words.append(keys[only] ?? String(only).uppercased())
        } else if !key.isEmpty {
            words.append(key)
        }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// `detail` with the shortcut added in words: "Splits the clip at the playhead. Shortcut: B."
    package static func hint(_ detail: String, shortcut display: String?) -> String {
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let display, let words = words(for: display) else { return detail }
        guard let last = detail.last else { return "Shortcut: \(words)." }
        return detail + (".!?…".contains(last) ? " " : ". ") + "Shortcut: \(words)."
    }
}

/// Collects messages for VoiceOver that arrive close together, so one action reported in two places is spoken once.
package struct AnnouncementQueue: Equatable, Sendable {
    package struct Announcement: Equatable, Sendable {
        package let text: String
        package let urgent: Bool
        var group: String? = nil
    }

    /// More than this at once would talk over the person, so only the newest are kept.
    package static let limit = 3

    private var waiting: [Announcement] = []

    package init() {}

    /// Adds a message. Returns false when there is nothing to say or it is already waiting. A message in a `group`
    /// replaces the one of that group still waiting, so stepping quickly through a list speaks only where it ended.
    @discardableResult
    package mutating func add(_ message: String, urgent: Bool = false, group: String? = nil) -> Bool {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return false }
        if let group { waiting.removeAll { $0.group == group } }
        // "Problem: X" from a banner and "X" from the status bar are one thing, so only the longer is kept.
        if let index = waiting.firstIndex(where: { Self.saysTheSame($0.text, message) }) {
            let isLonger = message.count > waiting[index].text.count
            waiting[index] = Announcement(text: isLonger ? message : waiting[index].text,
                                          urgent: urgent || waiting[index].urgent, group: group ?? waiting[index].group)
            return false
        }
        waiting.append(Announcement(text: message, urgent: urgent, group: group))
        if waiting.count > Self.limit {
            waiting.remove(at: waiting.firstIndex { !$0.urgent } ?? 0)
        }
        return true
    }

    /// Equal, or a whole message inside a longer one. Short words are left alone: "Photo" isn't "Photos imported".
    private static func saysTheSame(_ one: String, _ other: String) -> Bool {
        if one == other { return true }
        let (short, long) = one.count < other.count ? (one, other) : (other, one)
        return short.count >= 12 && long.hasSuffix(short)
    }

    /// Everything waiting as one announcement, failures first, and empties the queue.
    package mutating func take() -> Announcement? {
        guard !waiting.isEmpty else { return nil }
        let ordered = waiting.filter(\.urgent) + waiting.filter { !$0.urgent }
        waiting.removeAll()
        let text = ordered
            .map { ".!?…".contains($0.text.last ?? ".") ? $0.text : $0.text + "." }
            .joined(separator: " ")
        return Announcement(text: text, urgent: ordered.contains(where: \.urgent))
    }
}
