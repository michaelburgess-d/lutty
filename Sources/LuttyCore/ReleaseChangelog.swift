import Foundation

/// One concise user-facing item inside a release section of `CHANGELOG.md`.
public struct ReleaseChange: Equatable, Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public let title: String?
    public let summary: String
    public let isWhatsNew: Bool
    public let tryItDestination: String?
    public let tutorialID: String?

    public init(
        id: String,
        title: String? = nil,
        summary: String,
        isWhatsNew: Bool = false,
        tryItDestination: String? = nil,
        tutorialID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.isWhatsNew = isWhatsNew
        self.tryItDestination = tryItDestination
        self.tutorialID = tutorialID
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, summary, isWhatsNew, tryItDestination, tutorialID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        summary = try container.decode(String.self, forKey: .summary)
        isWhatsNew = try container.decodeIfPresent(Bool.self, forKey: .isWhatsNew) ?? false
        tryItDestination = try container.decodeIfPresent(String.self, forKey: .tryItDestination)
        tutorialID = try container.decodeIfPresent(String.self, forKey: .tutorialID)
    }
}

/// One user-facing What's New highlight paired with the release version it shipped in.
public struct WhatsNewItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let version: String
    public let change: ReleaseChange

    public init(id: String, version: String, change: ReleaseChange) {
        self.id = id
        self.version = version
        self.change = change
    }
}

/// One release heading and its bullet points from `CHANGELOG.md`.
public struct ReleaseEntry: Equatable, Hashable, Codable, Sendable, Identifiable {
    public let version: String
    public let date: String?
    public let subtitle: String?
    public let changes: [ReleaseChange]

    public var id: String { version }

    public init(version: String, date: String? = nil, subtitle: String? = nil, changes: [ReleaseChange]) {
        self.version = version
        self.date = date
        self.subtitle = subtitle
        self.changes = changes
    }

    /// Trimmed lowercased version key with a single leading `v` removed when followed by a digit.
    public var normalizedVersion: String {
        Self.normalizeVersion(version)
    }

    /// True when this section holds upcoming unreleased changes rather than a tagged release.
    public var isUnreleased: Bool {
        normalizedVersion == "unreleased"
    }

    /// Returns whether this entry matches a bundle short version such as `0.9.0`. Unreleased sections never match.
    public func matchesAppVersion(_ shortVersion: String?) -> Bool {
        guard !isUnreleased, let shortVersion else { return false }
        let normalizedApp = Self.normalizeVersion(shortVersion)
        return !normalizedApp.isEmpty && normalizedApp == normalizedVersion
    }

    /// Converts an ISO `YYYY-MM-DD` date into a compact display label like `5 Dec 2026`, or keeps raw text otherwise.
    public var displayDate: String? {
        guard let date = date?.trimmingCharacters(in: .whitespacesAndNewlines), !date.isEmpty else {
            return nil
        }
        guard let parsed = Self.parseISODate(date) else { return date }
        return Self.displayDateFormatter.string(from: parsed)
    }

    /// Compares two semantic version strings (such as `0.9.0` vs `v0.10.0`) numerically.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = normalizeVersion(lhs)
        let right = normalizeVersion(rhs)
        if left == right { return .orderedSame }

        guard let leftParsed = parseNumericVersion(left), let rightParsed = parseNumericVersion(right) else {
            return left.compare(right, options: .numeric)
        }

        let count = max(leftParsed.numbers.count, rightParsed.numbers.count)
        for idx in 0..<count {
            let a = idx < leftParsed.numbers.count ? leftParsed.numbers[idx] : 0
            let b = idx < rightParsed.numbers.count ? rightParsed.numbers[idx] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }

        switch (leftParsed.suffix, rightParsed.suffix) {
        case (nil, nil): return .orderedSame
        case (_?, nil): return .orderedAscending
        case (nil, _?): return .orderedDescending
        case let (a?, b?): return a.compare(b, options: .numeric)
        }
    }

    static func normalizeVersion(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.count >= 2, lower.hasPrefix("v"),
           let second = lower.dropFirst().first, second.isNumber {
            return String(lower.dropFirst())
        }
        return lower
    }

    private static func parseNumericVersion(_ normalized: String) -> (numbers: [Int], suffix: String?)? {
        guard !normalized.isEmpty else { return nil }
        let mainPart: String
        let suffix: String?
        if let dashIndex = normalized.firstIndex(of: "-") {
            mainPart = String(normalized[..<dashIndex])
            let rawSuffix = String(normalized[normalized.index(after: dashIndex)...])
            suffix = rawSuffix.isEmpty ? nil : rawSuffix
        } else {
            mainPart = normalized
            suffix = nil
        }
        let segments = mainPart.split(separator: ".", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        var numbers: [Int] = []
        numbers.reserveCapacity(segments.count)
        for segment in segments {
            guard !segment.isEmpty, segment.allSatisfy(\.isNumber), let value = Int(segment) else {
                return nil
            }
            numbers.append(value)
        }
        return (numbers, suffix)
    }

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = utc
        formatter.calendar = calendar
        formatter.timeZone = utc
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()

    private static func parseISODate(_ raw: String) -> Date? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = utc
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = utc
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return calendar.date(from: components)
    }
}

/// Parses and locates Lutty's user-facing release changelog (`CHANGELOG.md`).
public struct ReleaseChangelog: Equatable, Codable, Sendable {
    public let releases: [ReleaseEntry]

    public init(releases: [ReleaseEntry]) {
        self.releases = releases
    }

    /// Parses release headings (`## ...`) and concise bullet items (`- ` / `* `) from Markdown.
    /// Inline `<!-- whats-new [try:<destination>] [tutorial:<id>] -->` metadata comments on bullet lines
    /// populate `isWhatsNew`, `tryItDestination`, and `tutorialID` and are stripped from displayed text.
    /// Sections without bullet items are omitted so empty placeholders such as `## Unreleased` stay hidden.
    public static func parse(_ markdown: String) -> ReleaseChangelog {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let cleaned = stripNonMetadataHTMLComments(normalized)

        struct PendingSection {
            let version: String
            let date: String?
            let subtitle: String?
            var bullets: [String] = []
        }

        var sections: [PendingSection] = []
        var current: PendingSection?
        var openBulletIndex: Int?

        func flushSection() {
            if let existing = current, !existing.bullets.isEmpty {
                sections.append(existing)
            }
            current = nil
            openBulletIndex = nil
        }

        for rawLine in cleaned.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("## "), !line.hasPrefix("### ") {
                flushSection()
                let heading = stripHTMLComments(String(line.dropFirst(3))).trimmingCharacters(in: .whitespaces)
                if let parsed = parseHeading(heading) {
                    current = PendingSection(version: parsed.version, date: parsed.date, subtitle: parsed.subtitle)
                }
                continue
            }

            if line.hasPrefix("#") {
                openBulletIndex = nil
                continue
            }

            guard var active = current else { continue }

            if trimmed.isEmpty {
                openBulletIndex = nil
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    active.bullets.append(text)
                    openBulletIndex = active.bullets.count - 1
                } else {
                    openBulletIndex = nil
                }
                current = active
                continue
            }

            if let index = openBulletIndex, active.bullets.indices.contains(index) {
                active.bullets[index] += " " + trimmed
                current = active
            }
        }
        flushSection()

        let entries = sections.compactMap { section -> ReleaseEntry? in
            let changes = section.bullets.enumerated().compactMap { idx, rawBullet -> ReleaseChange? in
                let extracted = extractWhatsNewMetadata(from: rawBullet)
                guard !extracted.cleaned.isEmpty else { return nil }
                let split = splitLeadIn(extracted.cleaned)
                return ReleaseChange(
                    id: "\(section.version)#\(idx)",
                    title: split.title,
                    summary: split.summary,
                    isWhatsNew: extracted.isWhatsNew,
                    tryItDestination: extracted.tryItDestination,
                    tutorialID: extracted.tutorialID
                )
            }
            guard !changes.isEmpty else { return nil }
            return ReleaseEntry(
                version: section.version,
                date: section.date,
                subtitle: section.subtitle,
                changes: changes
            )
        }
        return ReleaseChangelog(releases: entries)
    }

    /// Returns releases ordered for Help › Updates: filters out `Unreleased` unless `includeUnreleased` is true,
    /// and pins the release matching `installedVersion` to index 0 while preserving changelog order for the rest.
    public func orderedForDisplay(installedVersion: String?, includeUnreleased: Bool) -> [ReleaseEntry] {
        var filtered = includeUnreleased ? releases : releases.filter { !$0.isUnreleased }
        if let installedVersion,
           let currentIndex = filtered.firstIndex(where: { $0.matchesAppVersion(installedVersion) }),
           currentIndex > 0 {
            let current = filtered.remove(at: currentIndex)
            filtered.insert(current, at: 0)
        }
        return filtered
    }

    /// Selects up to `limit` user-facing What's New items covering releases newer than `lastSeenVersion`
    /// (or the installed/latest release when `lastSeenVersion` is nil or already matches `installedVersion`).
    /// Prefers bullets marked `isWhatsNew == true`; falls back to the first `limit` bullets when none are marked.
    public func whatsNewItems(
        since lastSeenVersion: String?,
        installedVersion: String?,
        includeUnreleased: Bool = false,
        limit: Int = 5
    ) -> [WhatsNewItem] {
        guard limit > 0 else { return [] }
        let visible = includeUnreleased ? releases : releases.filter { !$0.isUnreleased }
        guard !visible.isEmpty else { return [] }

        let trimmedInstalled = installedVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedInstalled = trimmedInstalled.flatMap { $0.isEmpty ? nil : ReleaseEntry.normalizeVersion($0) }
        let trimmedLastSeen = lastSeenVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLastSeen = trimmedLastSeen.flatMap { $0.isEmpty ? nil : ReleaseEntry.normalizeVersion($0) }

        let targetReleases: [ReleaseEntry]
        if let lastSeen = normalizedLastSeen, lastSeen != normalizedInstalled {
            let newer = visible.filter { entry in
                if entry.isUnreleased {
                    return includeUnreleased
                }
                let aboveLastSeen = ReleaseEntry.compareVersions(entry.version, lastSeen) == .orderedDescending
                if let installed = normalizedInstalled {
                    let atOrBelowInstalled = ReleaseEntry.compareVersions(entry.version, installed) != .orderedDescending
                    return aboveLastSeen && atOrBelowInstalled
                }
                return aboveLastSeen
            }
            if !newer.isEmpty {
                targetReleases = newer
            } else if let fallback = currentOrLatestRelease(in: visible, installedVersion: installedVersion) {
                targetReleases = [fallback]
            } else {
                targetReleases = []
            }
        } else if let current = currentOrLatestRelease(in: visible, installedVersion: installedVersion) {
            targetReleases = [current]
        } else {
            targetReleases = []
        }

        let marked = targetReleases.flatMap { release in
            release.changes
                .filter(\.isWhatsNew)
                .map { WhatsNewItem(id: $0.id, version: release.version, change: $0) }
        }
        if !marked.isEmpty {
            return Array(marked.prefix(limit))
        }

        let fallback = targetReleases.flatMap { release in
            release.changes.map { WhatsNewItem(id: $0.id, version: release.version, change: $0) }
        }
        return Array(fallback.prefix(limit))
    }

    private func currentOrLatestRelease(in visible: [ReleaseEntry], installedVersion: String?) -> ReleaseEntry? {
        if let installedVersion, let current = visible.first(where: { $0.matchesAppVersion(installedVersion) }) {
            return current
        }
        return visible.first(where: { !$0.isUnreleased }) ?? visible.first
    }

    /// Finds a release matching `latest` (first released entry) or a version string such as `0.9.0`, `v0.9.0`,
    /// or `unreleased`.
    public func release(matching query: String) -> ReleaseEntry? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased() == "latest" {
            return releases.first { !$0.isUnreleased } ?? releases.first
        }
        let target = ReleaseEntry.normalizeVersion(trimmed)
        return releases.first { $0.normalizedVersion == target }
    }

    /// Resolves `CHANGELOG.md` from the app Resources bundle, executable sibling directory, current working
    /// directory ancestry, or source tree ancestry.
    public static func defaultURL(
        bundle: Bundle = .main,
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        sourceFilePath: String = #filePath
    ) -> URL? {
        let fm = FileManager.default
        if let resourceURL = bundle.url(forResource: "CHANGELOG", withExtension: "md"),
           isRegularFile(resourceURL, using: fm) {
            return resourceURL
        }

        let siblingURL = bundle.bundleURL.appending(path: "CHANGELOG.md")
        if isRegularFile(siblingURL, using: fm) {
            return siblingURL
        }

        var cursor = URL(fileURLWithPath: currentDirectory, isDirectory: true).standardizedFileURL
        for _ in 0...6 {
            for rel in ["Docs/CHANGELOG.md", "CHANGELOG.md"] {
                let candidate = cursor.appending(path: rel)
                if isRegularFile(candidate, using: fm) {
                    return candidate
                }
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path { break }
            cursor = parent
        }

        var sourceCursor = URL(fileURLWithPath: sourceFilePath).deletingLastPathComponent().standardizedFileURL
        for _ in 0...6 {
            let manifest = sourceCursor.appending(path: "Package.swift")
            if isRegularFile(manifest, using: fm) {
                for rel in ["Docs/CHANGELOG.md", "CHANGELOG.md"] {
                    let candidate = sourceCursor.appending(path: rel)
                    if isRegularFile(candidate, using: fm) {
                        return candidate
                    }
                }
            }
            let parent = sourceCursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == sourceCursor.path { break }
            sourceCursor = parent
        }
        return nil
    }

    /// Loads `CHANGELOG.md` from `defaultURL(...)`, returning an empty changelog if none is available or readable.
    public static func loadDefault(
        bundle: Bundle = .main,
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        sourceFilePath: String = #filePath
    ) -> ReleaseChangelog {
        guard let url = defaultURL(bundle: bundle, currentDirectory: currentDirectory, sourceFilePath: sourceFilePath),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            return ReleaseChangelog(releases: [])
        }
        return parse(content)
    }

    /// Reads the packaged app's `CFBundleShortVersionString` when available.
    public static func bundleShortVersion(bundle: Bundle = .main) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Private parsing helpers

    private static func isRegularFile(_ url: URL, using fm: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func stripNonMetadataHTMLComments(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index...].hasPrefix("<!--") {
                let contentStart = text.index(index, offsetBy: 4)
                if let endRange = text.range(of: "-->", range: contentStart..<text.endIndex) {
                    let inner = String(text[contentStart..<endRange.lowerBound])
                    if isWhatsNewCommentBody(inner) {
                        result.append(contentsOf: text[index..<endRange.upperBound])
                    }
                    index = endRange.upperBound
                    continue
                } else {
                    break
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func isWhatsNewCommentBody(_ inner: String) -> Bool {
        guard !inner.contains("\n") else { return false }
        let tokens = inner.split(whereSeparator: \.isWhitespace)
        guard let first = tokens.first?.lowercased() else { return false }
        return first == "whats-new" || first == "whatsnew"
    }

    private static func extractWhatsNewMetadata(
        from bullet: String
    ) -> (cleaned: String, isWhatsNew: Bool, tryItDestination: String?, tutorialID: String?) {
        var cleaned = ""
        cleaned.reserveCapacity(bullet.count)
        var isWhatsNew = false
        var tryItDestination: String?
        var tutorialID: String?

        var index = bullet.startIndex
        while index < bullet.endIndex {
            if bullet[index...].hasPrefix("<!--") {
                let contentStart = bullet.index(index, offsetBy: 4)
                if let endRange = bullet.range(of: "-->", range: contentStart..<bullet.endIndex) {
                    let inner = String(bullet[contentStart..<endRange.lowerBound])
                    if isWhatsNewCommentBody(inner) {
                        isWhatsNew = true
                        for rawToken in inner.split(whereSeparator: \.isWhitespace).dropFirst() {
                            let token = String(rawToken)
                            if token.lowercased().hasPrefix("try:") {
                                let value = String(token.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                                if !value.isEmpty { tryItDestination = value }
                            } else if token.lowercased().hasPrefix("tutorial:") {
                                let value = String(token.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
                                if !value.isEmpty { tutorialID = value }
                            }
                        }
                    }
                    index = endRange.upperBound
                    continue
                } else {
                    break
                }
            }
            cleaned.append(bullet[index])
            index = bullet.index(after: index)
        }

        let normalizedText = cleaned
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (normalizedText, isWhatsNew, tryItDestination, tutorialID)
    }

    private static func stripHTMLComments(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index...].hasPrefix("<!--") {
                if let endRange = text.range(of: "-->", range: index..<text.endIndex) {
                    index = endRange.upperBound
                    continue
                } else {
                    break
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func parseHeading(_ heading: String) -> (version: String, date: String?, subtitle: String?)? {
        let trimmed = heading.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        let parts = splitHeadingSegments(trimmed)
        let headExtracted = extractParenthesizedISODate(from: parts[0])
        let version = headExtracted.text
        guard !version.isEmpty else { return nil }

        var date = headExtracted.date
        var subtitleParts: [String] = []
        for segment in parts.dropFirst() {
            let candidate = segment.trimmingCharacters(in: .whitespaces)
            guard !candidate.isEmpty else { continue }
            if date == nil, isISODate(candidate) {
                date = candidate
            } else {
                subtitleParts.append(candidate)
            }
        }
        let subtitle = subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " — ")
        return (version, date, subtitle)
    }

    private static func splitHeadingSegments(_ text: String) -> [String] {
        var segments: [String] = []
        var current = ""
        let separators = [" — ", " – ", " - "]
        var index = text.startIndex
        while index < text.endIndex {
            if let sep = separators.first(where: { text[index...].hasPrefix($0) }) {
                segments.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index = text.index(index, offsetBy: sep.count)
            } else {
                current.append(text[index])
                index = text.index(after: index)
            }
        }
        segments.append(current.trimmingCharacters(in: .whitespaces))
        return segments
    }

    private static func extractParenthesizedISODate(from text: String) -> (text: String, date: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(")"), let openParen = trimmed.lastIndex(of: "(") else {
            return (trimmed, nil)
        }
        let inside = String(trimmed[trimmed.index(after: openParen)..<trimmed.index(before: trimmed.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        guard isISODate(inside) else { return (trimmed, nil) }
        let before = String(trimmed[..<openParen]).trimmingCharacters(in: .whitespaces)
        return before.isEmpty ? (trimmed, nil) : (before, inside)
    }

    private static func isISODate(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let month = Int(parts[1]), let day = Int(parts[2]),
              parts[0].allSatisfy(\.isNumber),
              (1...12).contains(month), (1...31).contains(day) else {
            return false
        }
        return true
    }

    private static func splitLeadIn(_ bullet: String) -> (title: String?, summary: String) {
        let trimmed = bullet.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("**") else {
            return (nil, trimmed)
        }
        let afterOpen = trimmed.index(trimmed.startIndex, offsetBy: 2)
        guard let closeRange = trimmed.range(of: "**", range: afterOpen..<trimmed.endIndex) else {
            return (nil, trimmed)
        }
        var rawTitle = String(trimmed[afterOpen..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        let remainder = String(trimmed[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)

        if rawTitle.hasSuffix(":") {
            rawTitle = String(rawTitle.dropLast()).trimmingCharacters(in: .whitespaces)
            if !rawTitle.isEmpty, !remainder.isEmpty {
                return (rawTitle, remainder)
            }
        }

        guard !rawTitle.isEmpty else { return (nil, trimmed) }
        let separators: [Character] = ["—", "–", "-", ":"]
        if let first = remainder.first, separators.contains(first) {
            let summary = String(remainder.dropFirst()).trimmingCharacters(in: .whitespaces)
            if !summary.isEmpty {
                return (rawTitle, summary)
            }
        }
        return (nil, trimmed)
    }
}
