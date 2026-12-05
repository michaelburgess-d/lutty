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
        case .utility: "Utility"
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

    /// The member of `group` that `step` places after or before `current` in display order (members missing
    /// from `order` follow, best first). Nil at either end or when `current` is not a member.
    public static func stepInGroup(from current: URL, group: CullGroup, order: [URL], step: Int) -> URL? {
        var position: [URL: Int] = [:]
        for (index, url) in order.enumerated() where position[url] == nil { position[url] = index }
        let rank = Dictionary(group.members.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let members = group.members.sorted { lhs, rhs in
            switch (position[lhs], position[rhs]) {
            case let (a?, b?): a < b
            case (_?, nil): true
            case (nil, _?): false
            default: (rank[lhs] ?? 0) < (rank[rhs] ?? 0)
            }
        }
        guard let index = members.firstIndex(of: current) else { return nil }
        let target = index + step
        return members.indices.contains(target) ? members[target] : nil
    }

    /// The next `limit` items to analyse: outward from `around` in `order` (the item, then its neighbours on
    /// alternate sides), then the rest of `order`, then pending items `order` does not list, by path.
    public static func prioritized(order: [URL], around: URL?, pending: Set<URL>, limit: Int) -> [URL] {
        guard limit > 0, !pending.isEmpty else { return [] }
        var result: [URL] = []
        var chosen: Set<URL> = []
        func take(_ url: URL) {
            guard result.count < limit, pending.contains(url), chosen.insert(url).inserted else { return }
            result.append(url)
        }
        if let around, let center = order.firstIndex(of: around) {
            take(order[center])
            var distance = 1
            while result.count < limit, center - distance >= 0 || center + distance < order.count {
                if center + distance < order.count { take(order[center + distance]) }
                if center - distance >= 0 { take(order[center - distance]) }
                distance += 1
            }
        }
        for url in order where result.count < limit { take(url) }
        if result.count < limit {
            for url in pending.subtracting(chosen).sorted(by: { $0.path < $1.path }) where result.count < limit {
                take(url)
            }
        }
        return result
    }

    /// The composite score on the 0–10 scale the UI shows, with one decimal.
    public static func displayScore(_ analysis: CullAnalysis) -> String {
        String(format: "%.1f", Double(max(0, min(1, analysis.compositeScore))) * 10)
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
