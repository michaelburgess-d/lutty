import Foundation

/// The Cull mode filter pills (plan 51). The same names and meanings as `media cull list --filter`.
public enum CullFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all, unreviewed, picks, rejects, best, issues

    public var title: String {
        switch self {
        case .all: "All"
        case .unreviewed: "Unreviewed"
        case .picks: "Picks"
        case .rejects: "Rejects"
        case .best: "Best"
        case .issues: "Issues"
        }
    }
}

extension CullIssue {
    /// The short name shown on tiles and in the viewer HUD.
    public var title: String {
        switch self {
        case .blurry: "Blurry"
        case .eyesClosed: "Eyes closed"
        case .overexposed: "Overexposed"
        case .underexposed: "Underexposed"
        case .utility: "Screenshot or document"
        }
    }
}

/// One tile in a Cull mode grid: a single item, a collapsed or expanded burst stack's head, or an expanded
/// stack's other member.
public struct CullTile: Hashable, Sendable {
    public let url: URL
    /// The stable key of the burst group this item belongs to (`CullBrowsing.groupKey`), or nil.
    public let groupKey: String?
    /// For a stack head, the members the stack holds under the current filter; otherwise 1.
    public let memberCount: Int
    public let isStackHead: Bool
    public let isExpanded: Bool

    public init(url: URL, groupKey: String? = nil, memberCount: Int = 1, isStackHead: Bool = false,
                isExpanded: Bool = false) {
        self.url = url
        self.groupKey = groupKey
        self.memberCount = memberCount
        self.isStackHead = isStackHead
        self.isExpanded = isExpanded
    }
}

/// Pure browsing helpers for Cull mode: filtering, burst stacks, auto-advance and analysis priority. The app's
/// `CullController` uses them so the rules are testable without a window.
public enum CullBrowsing {
    /// A key for a burst group that survives regrouping as long as its earliest member path does. `CullGroup.id`
    /// is positional ("group-3") and changes whenever an earlier group appears, so expanded stacks use this.
    public static func groupKey(_ group: CullGroup) -> String {
        group.members.map(\.path).min() ?? group.id
    }

    /// Each multi-member group by member URL.
    public static func membership(_ groups: [CullGroup]) -> [URL: CullGroup] {
        var result: [URL: CullGroup] = [:]
        for group in groups where group.members.count >= 2 {
            for member in group.members where result[member] == nil {
                result[member] = group
            }
        }
        return result
    }

    /// Whether an item passes a Cull filter. Matches `media cull list --filter`.
    public static func matches(_ url: URL, filter: CullFilter, mark: MediaMark, analysis: CullAnalysis?,
                               group: CullGroup?) -> Bool {
        switch filter {
        case .all: true
        case .unreviewed: mark == .unmarked
        case .picks: mark == .pick
        case .rejects: mark == .reject
        case .best: group.map { $0.members.count >= 2 && $0.bestURL == url } ?? false
        case .issues: analysis.map { $0.analysisFailed || !$0.issues.isEmpty } ?? false
        }
    }

    /// The tiles a Cull grid shows for `order`, the library's current display order.
    ///
    /// Items `include` rejects are left out. With stacks on, a burst's included members gather at the position
    /// of its first included member: collapsed, one head tile stands for them all; expanded, the head is followed
    /// by the other members in display order. The head is the group's best when it is included, else its first
    /// included member. A burst with one included member shows as a plain tile.
    public static func tiles(order: [URL], membership: [URL: CullGroup], stacksEnabled: Bool,
                             expanded: Set<String>, include: (URL) -> Bool) -> [CullTile] {
        var position: [URL: Int] = [:]
        position.reserveCapacity(order.count)
        for (index, url) in order.enumerated() where position[url] == nil { position[url] = index }

        var result: [CullTile] = []
        result.reserveCapacity(order.count)
        var emitted: Set<String> = []
        var seen: Set<URL> = []
        for url in order where include(url) && seen.insert(url).inserted {
            guard let group = membership[url] else {
                result.append(CullTile(url: url))
                continue
            }
            let key = groupKey(group)
            guard stacksEnabled else {
                result.append(CullTile(url: url, groupKey: key))
                continue
            }
            guard emitted.insert(key).inserted else { continue }
            let members = group.members
                .filter { position[$0] != nil && include($0) }
                .sorted { (position[$0] ?? .max) < (position[$1] ?? .max) }
            guard members.count >= 2 else {
                result.append(CullTile(url: url, groupKey: key))
                continue
            }
            let head = members.contains(group.bestURL) ? group.bestURL : members[0]
            let isExpanded = expanded.contains(key)
            result.append(CullTile(url: head, groupKey: key, memberCount: members.count, isStackHead: true,
                                   isExpanded: isExpanded))
            seen.formUnion(members)
            if isExpanded {
                for member in members where member != head {
                    result.append(CullTile(url: member, groupKey: key))
                }
            }
        }
        return result
    }

    /// The tile `step` places after (or before, when negative) `current`, for auto-advance and arrow keys. A
    /// member hidden inside a collapsed stack moves from its stack's head. Nil at either end, or when `current`
    /// is not shown.
    public static func advanceTarget(from current: URL, tiles: [CullTile], membership: [URL: CullGroup],
                                     step: Int = 1) -> URL? {
        var index = tiles.firstIndex { $0.url == current }
        if index == nil, let group = membership[current] {
            let key = groupKey(group)
            index = tiles.firstIndex { $0.groupKey == key && $0.isStackHead }
        }
        guard let index else { return nil }
        let target = index + step
        guard tiles.indices.contains(target) else { return nil }
        return tiles[target].url
    }

    /// The members of `group` that `order` lists and `include` keeps, in the order Cull mode shows them. With
    /// `headFirst` (stacks on) that is the expanded stack's order: the head (the best when included, else the first
    /// included member) and then the other members in display order. Without it, plain display order.
    public static func displayedMembers(of group: CullGroup, order: [URL], headFirst: Bool = true,
                                        include: (URL) -> Bool = { _ in true }) -> [URL] {
        var position: [URL: Int] = [:]
        for (index, url) in order.enumerated() where position[url] == nil { position[url] = index }
        var members = group.members
            .filter { position[$0] != nil && include($0) }
            .sorted { (position[$0] ?? .max) < (position[$1] ?? .max) }
        if headFirst, let best = members.firstIndex(of: group.bestURL), best > 0 {
            members.insert(members.remove(at: best), at: 0)
        }
        return members
    }

    /// The member of `group` that `step` places after or before `current` among `displayedMembers`, so ⌥← and ⌥→
    /// walk an expanded stack as it is drawn and never enter a member the filter hides. Nil at either end or when
    /// `current` is not one of them.
    public static func stepInGroup(from current: URL, group: CullGroup, order: [URL], headFirst: Bool = true,
                                   include: (URL) -> Bool = { _ in true }, step: Int) -> URL? {
        let members = displayedMembers(of: group, order: order, headFirst: headFirst, include: include)
        guard let index = members.firstIndex(of: current) else { return nil }
        let target = index + step
        return members.indices.contains(target) ? members[target] : nil
    }

    /// The next `limit` items to analyse: outward from `around` in `order` (the item, then its neighbours on
    /// alternate sides), then the rest of `order`, then pending items `order` does not list, by path. A one-off
    /// `CullAnalysisQueue`; a run keeps one queue so each chunk costs only what it takes.
    public static func prioritized(order: [URL], around: URL?, pending: Set<URL>, limit: Int) -> [URL] {
        var queue = CullAnalysisQueue(order: order, pending: pending)
        return queue.next(limit: limit, around: around)
    }

    /// Whether the Eye Loupe opens on its own for a file: eyes closed or a soft primary face. Nil when it doesn't.
    public static func loupeAutoReason(_ analysis: CullAnalysis?) -> String? {
        guard let analysis, !analysis.faces.isEmpty, !analysis.analysisFailed else { return nil }
        if analysis.eyesClosed { return "Eyes closed" }
        if let face = analysis.faceSharpnessScore, face < CullScoring.faceBlurThreshold { return "Soft face" }
        return nil
    }

    /// Whether the Eye Loupe shows for `url`: a still with faces, with the loupe on, or auto-shown and not turned
    /// off on this file.
    public static func loupeVisible(_ url: URL, analysis: CullAnalysis?, isStill: Bool, showLoupe: Bool,
                                    dismissed: URL?) -> Bool {
        guard let analysis, !analysis.faces.isEmpty, isStill else { return false }
        if showLoupe { return true }
        return dismissed != url && loupeAutoReason(analysis) != nil
    }

    /// F: hides the loupe when it shows (also for this file when auto-shown) and shows it when it doesn't. On a file
    /// without a loupe it only flips the preference.
    public static func toggledLoupe(current: URL?, showLoupe: Bool, dismissed: URL?,
                                    visible: Bool) -> (showLoupe: Bool, dismissed: URL?) {
        guard let current else { return (!showLoupe, dismissed) }
        if visible { return (false, current) }
        if showLoupe { return (false, dismissed) }
        return (true, nil)
    }

    /// Integer-aligned square crop rect centred on the eye line of `faceBox` (normalized Vision coordinates,
    /// bottom-left origin) inside `imageExtent`. Derived from the face width / eye span with a `minSide` floor
    /// (default 176 px for 1:1 on an 88 pt @2x loupe) so small faces aren't upscaled beyond 1:1 and high-res
    /// portraits frame both eyes rather than just the nose bridge. Always clamped strictly inside `imageExtent.integral`.
    public static func faceLoupeCropRect(faceBox: CGRect, imageExtent: CGRect, minSide: CGFloat = 176) -> CGRect? {
        let bounds = imageExtent.integral
        guard !bounds.isInfinite, !bounds.isEmpty, bounds.width >= 1, bounds.height >= 1 else { return nil }
        let faceWidth = max(0, faceBox.width) * bounds.width
        let faceHeight = max(0, faceBox.height) * bounds.height
        let desiredSide = max(minSide, faceWidth * 1.05, faceHeight * 0.65)
        let maxSide = min(bounds.width, bounds.height)
        let side = max(1, min(desiredSide.rounded(), maxSide))
        let centerX = bounds.minX + faceBox.midX * bounds.width
        let eyeY = bounds.minY + (faceBox.minY + faceBox.height * 0.62) * bounds.height
        let maxX = bounds.maxX - side
        let maxY = bounds.maxY - side
        let x = min(max((centerX - side / 2).rounded(), bounds.minX), maxX)
        let y = min(max((eyeY - side / 2).rounded(), bounds.minY), maxY)
        let rect = CGRect(x: x, y: y, width: side, height: side).intersection(bounds)
        return rect.isEmpty ? nil : rect
    }

    /// The composite score on the 0–10 scale the UI shows, with one decimal.
    public static func displayScore(_ analysis: CullAnalysis) -> String {
        String(format: "%.1f", Double(max(0, min(1, analysis.compositeScore))) * 10)
    }

    /// Plain-text summary of the current file's fired signals from `CullAnalysis` (`UX-094`),
    /// e.g. `"Sharp · Well exposed · No faces"` or `"Blurry · Eyes closed"`.
    public static func signalSummary(_ analysis: CullAnalysis) -> String {
        if analysis.analysisFailed {
            return analysis.failureReason ?? "Couldn't be analysed"
        }
        var parts: [String] = []
        parts.append(analysis.isBlurry ? "Blurry" : "Sharp")
        if analysis.isOverexposed && analysis.isUnderexposed {
            parts.append("Clipped highlights & shadows")
        } else if analysis.isOverexposed {
            parts.append("Overexposed")
        } else if analysis.isUnderexposed {
            parts.append("Underexposed")
        } else {
            parts.append("Well exposed")
        }
        if analysis.faces.isEmpty {
            parts.append("No faces")
        } else if analysis.eyesClosed {
            parts.append("Eyes closed")
        } else if let faceSharpness = analysis.faceSharpnessScore,
                  faceSharpness < CullScoring.faceBlurThreshold {
            parts.append("Soft face")
        } else {
            parts.append(analysis.faces.count == 1 ? "1 face · Eyes open" : "\(analysis.faces.count) faces · Eyes open")
        }
        if analysis.isUtility == true {
            parts.append("Utility shot")
        }
        return parts.joined(separator: " · ")
    }

    /// The 1-based rank of `url` in its group, best first.
    public static func rank(of url: URL, in group: CullGroup) -> Int? {
        group.members.firstIndex(of: url).map { $0 + 1 }
    }

    /// A spoken summary for a stack tile, such as "Burst of 5, best shot, picked".
    public static func stackSummary(count: Int, isBest: Bool, mark: MediaMark) -> String {
        var parts = ["Burst of \(count)"]
        if isBest { parts.append("best shot") }
        switch mark {
        case .pick: parts.append("picked")
        case .reject: parts.append("rejected")
        case .unmarked: break
        }
        return parts.joined(separator: ", ")
    }

    /// Mark changes for "Pick Best in Group": the group's best becomes a pick.
    public static func pickBestChanges(group: CullGroup, existingMarks: (URL) -> MediaMark) -> [URL: MediaMark] {
        existingMarks(group.bestURL) == .pick ? [:] : [group.bestURL: .pick]
    }

    /// Mark changes for "Reject Others in Group": every member except `keeper` becomes a reject.
    public static func rejectOthersChanges(group: CullGroup, keeping keeper: URL,
                                           existingMarks: (URL) -> MediaMark) -> [URL: MediaMark] {
        var changes: [URL: MediaMark] = [:]
        for member in group.members where member != keeper && existingMarks(member) != .reject {
            changes[member] = .reject
        }
        return changes
    }
}

/// The order a Cull analysis run takes files in, built once per run. Each `next` call walks outward from the file in
/// the preview, remembering how far it got, so a run over N files costs O(N) per centre rather than rescanning
/// finished files for every chunk. Moving the centre restarts the walk there.
public struct CullAnalysisQueue: Sendable {
    private let items: [URL]
    /// `items[..<displayCount]` is the display order; the rest are pending files it does not list, by path.
    private let displayCount: Int
    private let position: [URL: Int]
    private var pending: [Bool]
    public private(set) var remaining: Int
    private var centre: Int?
    private var low = 0
    private var high = 0
    private var rightNext = true
    private var frontCursor = 0
    private var extraCursor: Int

    public init(order: [URL], pending files: Set<URL>) {
        var items: [URL] = []
        var position: [URL: Int] = [:]
        items.reserveCapacity(order.count)
        for url in order where position[url] == nil {
            position[url] = items.count
            items.append(url)
        }
        displayCount = items.count
        for url in files.filter({ position[$0] == nil }).sorted(by: { $0.path < $1.path }) {
            position[url] = items.count
            items.append(url)
        }
        self.items = items
        self.position = position
        pending = items.map(files.contains)
        remaining = pending.count { $0 }
        extraCursor = displayCount
    }

    public var isEmpty: Bool { remaining == 0 }

    /// Takes up to `limit` pending files, nearest `around` first. Matches `CullBrowsing.prioritized`.
    public mutating func next(limit: Int, around: URL?) -> [URL] {
        guard limit > 0, remaining > 0 else { return [] }
        var result: [URL] = []
        func take(_ index: Int) {
            guard pending[index] else { return }
            pending[index] = false
            remaining -= 1
            result.append(items[index])
        }
        if let around, let index = position[around], index < displayCount {
            if centre != index {
                centre = index
                low = index
                high = index
                rightNext = true
                take(index)
            }
            while result.count < limit, low > 0 || high < displayCount - 1 {
                let canRight = high < displayCount - 1
                if canRight && (rightNext || low == 0) {
                    high += 1
                    take(high)
                    rightNext = false
                } else {
                    low -= 1
                    take(low)
                    rightNext = true
                }
            }
        }
        while result.count < limit, frontCursor < displayCount {
            take(frontCursor)
            frontCursor += 1
        }
        while result.count < limit, extraCursor < items.count {
            take(extraCursor)
            extraCursor += 1
        }
        return result
    }
}
