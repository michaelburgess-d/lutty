import Foundation

package struct PaletteEntry: Identifiable, Equatable, Sendable {
    package enum Kind: String, Sendable {
        case action, tab, style, recipe, exportPreset, textPreset, unifyStyle, control, setting, media, recentFolder
    }

    package let id: String
    package let kind: Kind
    package let title: String
    package let keywords: [String]
    package let shortcutText: String?
    package let suggestedAction: String
    package let disabledReason: String?
    package let shortcutAction: ShortcutAction?

    package var isEnabled: Bool { disabledReason == nil }

    package init(id: String, kind: Kind, title: String, keywords: [String] = [], shortcutText: String? = nil,
                 suggestedAction: String, disabledReason: String? = nil, shortcutAction: ShortcutAction? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.keywords = keywords
        self.shortcutText = shortcutText
        self.suggestedAction = suggestedAction
        self.disabledReason = disabledReason
        self.shortcutAction = shortcutAction
    }
}

package struct PaletteIndex: Sendable {
    package struct Usage: Sendable {
        package let lastUsed: Date?
        package let count: Int

        package init(lastUsed: Date? = nil, count: Int = 0) {
            self.lastUsed = lastUsed
            self.count = count
        }
    }

    private let entries: [IndexedEntry]

    /// The first entry with a given ID wins. Supply entries in provider priority order.
    package init(entries: [PaletteEntry]) {
        var ids = Set<String>()
        self.entries = entries.compactMap { entry in
            guard ids.insert(entry.id).inserted else { return nil }
            return IndexedEntry(entry: entry, title: SearchText(entry.title), keywords: entry.keywords.map(SearchText.init))
        }
    }

    /// The caller supplies the same capability check it uses at execution time.
    /// The reason records availability when the entries were generated.
    package static func shortcutEntries(profile: ShortcutProfile = ShortcutProfile(),
                                        disabledReason: (ShortcutAction) -> String? = { _ in nil }) -> [PaletteEntry] {
        ShortcutAction.allCases.map { action in
            let bindings = profile.bindings(for: action).map(\.display)
            return PaletteEntry(id: "action:\(action.rawValue)", kind: .action, title: action.title,
                                keywords: action.paletteKeywords,
                                shortcutText: bindings.isEmpty ? nil : bindings.joined(separator: ", "),
                                suggestedAction: "Run", disabledReason: disabledReason(action), shortcutAction: action)
        }
    }

    /// Search includes disabled entries. Matching and title ties use the first 512 Unicode scalars of each field.
    /// Overlong queries and nonpositive limits return no results.
    package func search(_ query: String, usage: [String: Usage] = [:], limit: Int = .max) -> [PaletteEntry] {
        guard limit > 0 else { return [] }
        let (query, truncated) = SearchText.normalized(query)
        guard !truncated else { return [] }

        let ranked = entries.compactMap { entry -> (entry: IndexedEntry, match: Match, usage: Usage)? in
            guard let match = query.isEmpty ? .unfiltered : entry.match(query) else { return nil }
            return (entry, match, usage[entry.entry.id] ?? Usage())
        }.sorted { lhs, rhs in
            if lhs.match != rhs.match { return lhs.match.rawValue < rhs.match.rawValue }
            switch (lhs.usage.lastUsed, rhs.usage.lastUsed) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if lhs.usage.count != rhs.usage.count { return lhs.usage.count > rhs.usage.count }
            if lhs.entry.title.value != rhs.entry.title.value { return lhs.entry.title.value < rhs.entry.title.value }
            return lhs.entry.entry.id < rhs.entry.entry.id
        }
        return ranked.prefix(limit).map { $0.entry.entry }
    }

    private enum Match: Int {
        case exactTitle, titlePrefix, wordStart, fuzzy, unfiltered
    }

    private struct IndexedEntry: Sendable {
        let entry: PaletteEntry
        let title: SearchText
        let keywords: [SearchText]

        func match(_ query: String) -> Match? {
            if !title.truncated, title.value == query { return .exactTitle }
            if title.value.hasPrefix(query) { return .titlePrefix }
            if title.matchesWordStart(query) { return .wordStart }

            var fuzzy = PaletteIndex.isSubsequence(query, of: title.value)
            for keyword in keywords {
                if keyword.value.hasPrefix(query) || keyword.matchesWordStart(query) { return .wordStart }
                if !fuzzy { fuzzy = PaletteIndex.isSubsequence(query, of: keyword.value) }
            }
            return fuzzy ? .fuzzy : nil
        }
    }

    private struct SearchText: Sendable {
        private static let scalarLimit = 512
        private static let searchLocale = Locale(identifier: "en_US_POSIX")

        let value: String
        let truncated: Bool
        private let wordStarts: [String.Index]

        init(_ source: String) {
            let (value, truncated) = Self.normalized(source)
            self.value = value
            self.truncated = truncated
            var starts: [String.Index] = []
            var startsWord = true
            for index in value.indices {
                let character = value[index]
                let separatesWords = character.isWhitespace || character.isPunctuation
                if startsWord && !separatesWords { starts.append(index) }
                startsWord = separatesWords
            }
            wordStarts = starts
        }

        static func normalized(_ source: String) -> (String, truncated: Bool) {
            // Bound the input before folding, even if one grapheme spans many scalars.
            let scalars = source.unicodeScalars
            let end = scalars.index(scalars.startIndex, offsetBy: scalarLimit, limitedBy: scalars.endIndex)
                ?? scalars.endIndex
            let folded = String(scalars[..<end]).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                         locale: searchLocale)
            return (folded.split(whereSeparator: \.isWhitespace).joined(separator: " "), end != scalars.endIndex)
        }

        func matchesWordStart(_ query: String) -> Bool {
            wordStarts.contains { value[$0...].hasPrefix(query) }
                || PaletteIndex.isSubsequence(query, of: wordStarts.lazy.map { value[$0] })
        }
    }

    private static func isSubsequence(_ query: String, of text: some Sequence<Character>) -> Bool {
        var pending = query.makeIterator()
        guard var next = pending.next() else { return true }
        for character in text where character == next {
            guard let following = pending.next() else { return true }
            next = following
        }
        return false
    }
}

private extension ShortcutAction {
    var paletteKeywords: [String] {
        let aliases: [String] = switch self {
        case .openFolder: ["browse", "directory"]
        case .importMedia: ["import", "add files"]
        case .importStyles: ["look", "LUT"]
        case .playPause: ["transport", "playback"]
        case .zoomActual: ["100%", "one to one"]
        case .split: ["cut", "slice"]
        case .deleteSection: ["trim", "remove segment"]
        case .autoFrame: ["reframe", "smart crop"]
        case .grabFrame: ["still", "snapshot"]
        case .revealOutput: ["Finder", "output folder"]
        case .resetUI: ["reset layout", "default layout", "restore panels", "interface"]
        case .toggleSafeZoneGuide: ["safe zone", "instagram", "reel", "story", "overlay", "guide", "grid crop"]
        case .setReelCover: ["reel cover", "thumbnail", "poster", "instagram", "grid offset"]
        case .toggleProfileGrid: ["profile grid", "instagram grid", "3:4", "multi preview"]
        case .copyCaption: ["caption", "alt text", "post notes", "instagram", "clipboard"]
        case .shareLastExport: ["airdrop", "share", "export", "iphone", "handoff", "photos album"]
        default: []
        }
        return aliases + [rawValue, group.rawValue]
    }
}
