import CoreMedia
import Foundation

/// One tile in a grid with clip-version stacking: a plain item, a collapsed or expanded version stack's head,
/// or an expanded stack's other member.
public struct MediaVersionTile: Hashable, Sendable {
    public let url: URL
    /// Normalized keeper path identifying the stack (`MediaVersions.stackKey`), or nil for plain items.
    public let stackKey: String?
    /// For a stack head, the number of visible members in the stack; otherwise 1.
    public let memberCount: Int
    public let isStackHead: Bool
    public let isExpanded: Bool
    /// The member record when this tile represents a non-keeper version (including when the keeper is hidden).
    public let member: MediaVersions.Member?
    public let isKeeper: Bool

    public init(
        url: URL,
        stackKey: String? = nil,
        memberCount: Int = 1,
        isStackHead: Bool = false,
        isExpanded: Bool = false,
        member: MediaVersions.Member? = nil,
        isKeeper: Bool = false
    ) {
        self.url = url
        self.stackKey = stackKey
        self.memberCount = memberCount
        self.isStackHead = isStackHead
        self.isExpanded = isExpanded
        self.member = member
        self.isKeeper = isKeeper
    }
}

extension MediaVersions {
    /// Categories offered by Media's Reject Flagged menu and CLI flag filters (plan 53).
    public enum FlaggedCategory: String, CaseIterable, Sendable {
        case duplicates
        case tooShort = "too-short"
        case accidental
        case all

        public var title: String {
            switch self {
            case .duplicates: "Duplicates"
            case .tooShort: "Too Short"
            case .accidental: "Accidental"
            case .all: "All Flagged"
            }
        }
    }

    /// Stable stack key derived from the normalized keeper path.
    public static func stackKey(_ stack: Stack) -> String {
        URL(fileURLWithPath: stack.keeper).standardizedFileURL.path
    }

    /// Canonical path used for matching URLs against stack keepers and members.
    public static func normalizedPath(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// Maps every normalized file path in `stacks` to its owning stack.
    public static func stackMembership(_ stacks: [Stack]) -> [String: Stack] {
        var result: [String: Stack] = [:]
        for stack in stacks where !stack.members.isEmpty {
            let keeperPath = stackKey(stack)
            if result[keeperPath] == nil { result[keeperPath] = stack }
            for member in stack.members {
                let memberPath = normalizedPath(member.url)
                if result[memberPath] == nil { result[memberPath] = stack }
            }
        }
        return result
    }

    /// Builds grid tiles for `order` with optional version stacking, mirroring `CullBrowsing.tiles`.
    ///
    /// With `stacksEnabled == true`, visible members of a stack gather at the position of the first visible member:
    /// collapsed shows one head tile (keeper when present, else first visible member) with `memberCount`; expanded
    /// shows the head followed by the other visible members in display order. A stack with only one visible member
    /// renders as a plain tile.
    public static func tiles(
        order: [URL],
        stacks: [Stack],
        stacksEnabled: Bool,
        expanded: Set<String>
    ) -> [MediaVersionTile] {
        var stackByPath: [String: Stack] = [:]
        var memberByPath: [String: Member] = [:]
        for stack in stacks where !stack.members.isEmpty {
            let keeperPath = stackKey(stack)
            if stackByPath[keeperPath] == nil { stackByPath[keeperPath] = stack }
            for member in stack.members {
                let memberPath = normalizedPath(member.url)
                if stackByPath[memberPath] == nil { stackByPath[memberPath] = stack }
                if memberByPath[memberPath] == nil { memberByPath[memberPath] = member }
            }
        }

        if stackByPath.isEmpty {
            var seen: Set<String> = []
            seen.reserveCapacity(order.count)
            return order.compactMap { seen.insert(normalizedPath($0)).inserted ? MediaVersionTile(url: $0) : nil }
        }

        let paths = order.map(normalizedPath)
        var positionByPath: [String: Int] = [:]
        var urlByPath: [String: URL] = [:]
        positionByPath.reserveCapacity(order.count)
        urlByPath.reserveCapacity(order.count)
        for (index, url) in order.enumerated() {
            let path = paths[index]
            if positionByPath[path] == nil {
                positionByPath[path] = index
                urlByPath[path] = url
            }
        }

        var result: [MediaVersionTile] = []
        result.reserveCapacity(order.count)
        var emittedStacks: Set<String> = []
        var seenPaths: Set<String> = []

        for (url, path) in zip(order, paths) {
            guard seenPaths.insert(path).inserted else { continue }
            guard let stack = stackByPath[path] else {
                result.append(MediaVersionTile(url: url))
                continue
            }
            let key = stackKey(stack)
            let isKeeper = path == key
            let member = memberByPath[path]
            guard stacksEnabled else {
                result.append(MediaVersionTile(
                    url: url,
                    stackKey: key,
                    memberCount: 1,
                    isStackHead: false,
                    isExpanded: false,
                    member: member,
                    isKeeper: isKeeper
                ))
                continue
            }
            guard emittedStacks.insert(key).inserted else { continue }

            var candidatePaths: [String] = [key]
            candidatePaths.append(contentsOf: stack.members.map { normalizedPath($0.url) })
            var uniqueVisible: [String] = []
            var seenInStack: Set<String> = []
            for candidatePath in candidatePaths where positionByPath[candidatePath] != nil {
                if seenInStack.insert(candidatePath).inserted {
                    uniqueVisible.append(candidatePath)
                }
            }
            uniqueVisible.sort { (positionByPath[$0] ?? .max) < (positionByPath[$1] ?? .max) }

            guard uniqueVisible.count >= 2 else {
                result.append(MediaVersionTile(
                    url: url,
                    stackKey: key,
                    memberCount: 1,
                    isStackHead: false,
                    isExpanded: false,
                    member: member,
                    isKeeper: isKeeper
                ))
                continue
            }

            let headPath = uniqueVisible.contains(key) ? key : uniqueVisible[0]
            let headURL = urlByPath[headPath] ?? url
            let isExpanded = expanded.contains(key)
            result.append(MediaVersionTile(
                url: headURL,
                stackKey: key,
                memberCount: uniqueVisible.count,
                isStackHead: true,
                isExpanded: isExpanded,
                member: memberByPath[headPath],
                isKeeper: headPath == key
            ))
            seenPaths.formUnion(uniqueVisible)

            if isExpanded {
                for memberPath in uniqueVisible where memberPath != headPath {
                    guard let memberURL = urlByPath[memberPath] else { continue }
                    result.append(MediaVersionTile(
                        url: memberURL,
                        stackKey: key,
                        memberCount: 1,
                        isStackHead: false,
                        isExpanded: false,
                        member: memberByPath[memberPath],
                        isKeeper: memberPath == key
                    ))
                }
            }
        }
        return result
    }

    /// The tile `step` places after (or before, when negative) `current`, for arrow-key navigation.
    /// A member hidden inside a collapsed version stack moves from its stack's head.
    /// Returns `nil` at either end, or when `current` is not represented in `tiles`.
    public static func advanceTarget(
        from current: URL,
        tiles: [MediaVersionTile],
        stacks: [Stack],
        step: Int = 1
    ) -> URL? {
        let currentPath = normalizedPath(current)
        var index = tiles.firstIndex { normalizedPath($0.url) == currentPath }
        if index == nil, let stack = stackMembership(stacks)[currentPath] {
            let key = stackKey(stack)
            index = tiles.firstIndex { $0.stackKey == key && $0.isStackHead }
        }
        guard let index else { return nil }
        let target = index + step
        guard tiles.indices.contains(target) else { return nil }
        return tiles[target].url
    }

    /// Spoken VoiceOver summary for a version stack head tile.
    public static func stackSummary(
        count: Int,
        keeperTitle: String,
        mark: MediaMark,
        confirmedTrims: Int,
        duplicates: Int
    ) -> String {
        var parts = ["Version stack of \(count) for \(keeperTitle)"]
        if duplicates > 0 {
            parts.append(duplicates == 1 ? "1 duplicate" : "\(duplicates) duplicates")
        }
        if confirmedTrims > 0 {
            parts.append(confirmedTrims == 1 ? "1 confirmed trim" : "\(confirmedTrims) confirmed trims")
        }
        switch mark {
        case .pick: parts.append("picked")
        case .reject: parts.append("rejected")
        case .unmarked: break
        }
        return parts.joined(separator: ", ")
    }

    /// Formats a source-time range such as `0:08–0:45` or `1:02:03–1:05:10`.
    public static func formatTimeRange(_ range: ConfirmedRange) -> String {
        "\(formatTimestamp(range.start))–\(formatTimestamp(range.end))"
    }

    /// Compact pill label shown on expanded non-keeper version members.
    public static func memberBadgeText(_ member: Member) -> String {
        switch member.relation {
        case .duplicate:
            return "Dup"
        case .duplicateCandidate:
            return "Dup?"
        case .trim:
            if let range = member.range, range.isValid {
                return "Trim \(formatTimeRange(range))"
            }
            return "Trim"
        case .trimCandidate:
            return "Trim?"
        }
    }

    /// Returns whether `member` in `stack` counts as a flagged duplicate.
    /// When confirmation has run on the member or stack, only confirmed `.duplicate` members count;
    /// when unconfirmed (`metadataOnly` with `member.evidence == nil`), `.duplicateCandidate` counts.
    public static func isFlaggedDuplicate(_ member: Member, in stack: Stack) -> Bool {
        if member.relation == .duplicate { return true }
        guard member.relation == .duplicateCandidate else { return false }
        return member.evidence == nil && stack.evidence == .metadataOnly
    }

    /// Returns URLs from `urls` matching `category`, preserving input order with no duplicates.
    public static func flaggedURLs(
        in urls: [URL],
        catalog: [URL: MediaMetadata],
        stacks: [Stack],
        cullAnalyses: [URL: CullAnalysis],
        category: FlaggedCategory
    ) -> [URL] {
        var duplicatePaths: Set<String> = []
        if category == .duplicates || category == .all {
            for stack in stacks {
                for member in stack.members where isFlaggedDuplicate(member, in: stack) {
                    duplicatePaths.insert(normalizedPath(member.url))
                }
            }
        }

        var metadataByPath: [String: MediaMetadata] = [:]
        if category == .tooShort || category == .all {
            metadataByPath.reserveCapacity(catalog.count)
            for (url, meta) in catalog {
                metadataByPath[normalizedPath(url)] = meta
            }
        }

        var analysisByPath: [String: CullAnalysis] = [:]
        if category == .accidental || category == .all {
            analysisByPath.reserveCapacity(cullAnalyses.count)
            for (url, analysis) in cullAnalyses {
                analysisByPath[normalizedPath(url)] = analysis
            }
        }

        var seen: Set<String> = []
        var result: [URL] = []
        for url in urls {
            let path = normalizedPath(url)
            guard seen.insert(path).inserted else { continue }
            let isDup = duplicatePaths.contains(path)
            let isTooShort = (catalog[url] ?? metadataByPath[path])?.flags.contains(.tooShort) == true
            let analysis = cullAnalyses[url] ?? analysisByPath[path]
            let isAccidental = analysis.map {
                !$0.analysisFailed && ($0.issues.contains(.blurry) || $0.issues.contains(.utility))
            } ?? false

            let matched: Bool = switch category {
            case .duplicates: isDup
            case .tooShort: isTooShort
            case .accidental: isAccidental
            case .all: isDup || isTooShort || isAccidental
            }
            if matched { result.append(url) }
        }
        return result
    }

    /// Mark changes to reject flagged items in `category`. Never overwrites existing marks unless `overwrite == true`.
    public static func rejectFlaggedChanges(
        in urls: [URL],
        catalog: [URL: MediaMetadata],
        stacks: [Stack],
        cullAnalyses: [URL: CullAnalysis],
        category: FlaggedCategory,
        existingMarks: (URL) -> MediaMark,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        let flagged = flaggedURLs(
            in: urls,
            catalog: catalog,
            stacks: stacks,
            cullAnalyses: cullAnalyses,
            category: category
        )
        var changes: [URL: MediaMark] = [:]
        for url in flagged {
            let current = existingMarks(url)
            guard current != .reject, overwrite || current == .unmarked else { continue }
            changes[url] = .reject
        }
        return changes
    }

    /// Mark changes for "Pick Keeper": marks the stack's keeper as `.pick`.
    public static func pickKeeperChanges(
        stack: Stack,
        existingMarks: (URL) -> MediaMark
    ) -> [URL: MediaMark] {
        let keeper = stack.keeperURL
        return existingMarks(keeper) == .pick ? [:] : [keeper: .pick]
    }

    /// Mark changes for "Reject Duplicates in Stack": marks duplicate members as `.reject`.
    /// Never overwrites existing marks unless `overwrite == true`.
    public static func rejectDuplicatesChanges(
        stack: Stack,
        existingMarks: (URL) -> MediaMark,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        var changes: [URL: MediaMark] = [:]
        for member in stack.members where isFlaggedDuplicate(member, in: stack) {
            let url = member.url
            let current = existingMarks(url)
            guard current != .reject, overwrite || current == .unmarked else { continue }
            changes[url] = .reject
        }
        return changes
    }

    /// Mark changes for "Reject Other Versions": marks every member of `stack` except `keeping` as `.reject`.
    /// Never overwrites existing marks unless `overwrite == true`.
    public static func rejectOthersChanges(
        stack: Stack,
        keeping kept: URL,
        existingMarks: (URL) -> MediaMark,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        let keptPath = normalizedPath(kept)
        var changes: [URL: MediaMark] = [:]
        for url in stack.allURLs where normalizedPath(url) != keptPath {
            let current = existingMarks(url)
            guard current != .reject, overwrite || current == .unmarked else { continue }
            changes[url] = .reject
        }
        return changes
    }

    /// Converts a confirmed `.trim` member's range into a kept `.trim` `Moment` clamped cleanly to `keeperDuration`.
    public static func trimMoment(for member: Member, keeperDuration: CMTime) throws -> Moment? {
        guard member.relation == .trim, let range = member.range, range.isValid else { return nil }
        guard TimelineTimeMath.isTimelineTime(keeperDuration), keeperDuration > .zero else { return nil }
        let maxSeconds = keeperDuration.seconds
        guard maxSeconds.isFinite, maxSeconds > 0 else { return nil }

        let clampedStart = max(0, min(range.start, maxSeconds))
        let clampedEnd = max(0, min(range.end, maxSeconds))
        guard clampedEnd - clampedStart >= 0.002 else { return nil }

        let timescale: CMTimeScale = 600
        let startTime = CMTime(seconds: clampedStart, preferredTimescale: timescale)
        let rawEnd = CMTime(seconds: clampedEnd, preferredTimescale: timescale)
        let endTime = min(rawEnd, keeperDuration)
        guard startTime >= .zero, startTime < endTime else { return nil }

        let label = URL(fileURLWithPath: member.file).deletingPathExtension().lastPathComponent
        return try Moment(
            sourceTime: startTime,
            sourceStart: startTime,
            sourceEnd: endTime,
            origin: .trim,
            score: 1.0,
            reasons: [.trim],
            state: .kept,
            label: label.isEmpty ? nil : label
        )
    }

    /// Returns true when `existing` already holds a non-dismissed `.trim` moment matching `candidate`'s `[start, end]`
    /// within `toleranceSeconds` (default 0.25 s).
    public static func hasMatchingTrimMoment(
        _ candidate: Moment,
        in existing: ClipMoments,
        toleranceSeconds: Double = 0.25
    ) -> Bool {
        let start = candidate.sourceStart.seconds
        let end = candidate.sourceEnd.seconds
        return existing.moments.contains { moment in
            moment.origin == .trim
                && moment.state != .dismissed
                && abs(moment.sourceStart.seconds - start) <= toleranceSeconds
                && abs(moment.sourceEnd.seconds - end) <= toleranceSeconds
        }
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let whole = Int(seconds.rounded(.down))
        let hours = whole / 3600
        let minutes = (whole / 60) % 60
        let secs = whole % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
