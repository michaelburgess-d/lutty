import Foundation

/// What Cull shows: the three piles, and three quieter lists. The same names and meanings as `media cull list --filter`.
public enum CullFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case picks, unreviewed, all, rejects, best, issues

    /// Reads a name from the command line. `review` is the pile's own name.
    public init?(name: String) {
        self.init(rawValue: name == "review" ? "unreviewed" : name)
    }

    public init(_ pile: PickPile) {
        self = switch pile {
        case .picks: .picks
        case .review: .unreviewed
        case .all: .all
        }
    }

    public var pile: PickPile? {
        switch self {
        case .picks: .picks
        case .unreviewed: .review
        case .all: .all
        case .rejects, .best, .issues: nil
        }
    }

    public var title: String {
        switch self {
        case .picks: "★5"
        case .unreviewed: "To Review"
        case .all: "All"
        case .rejects: "Rejects"
        case .best: "Best of Each Burst"
        case .issues: "With Problems"
        }
    }
}

extension CullIssue {
    /// The short name shown on tiles and in the viewer HUD.
    public var title: String {
        switch self {
        case .blurry: "Blurred"
        case .eyesClosed: "Eyes closed"
        case .overexposed: "Too bright"
        case .underexposed: "Too dark"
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

    /// Each burst's stable key by member.
    public static func burstKeys(_ groups: [CullGroup]) -> [URL: String] {
        var result: [URL: String] = [:]
        for group in groups where group.members.count >= 2 {
            let key = groupKey(group)
            for member in group.members where result[member] == nil { result[member] = key }
        }
        return result
    }

    /// What `PickOrder` needs to know about each picture of `order`.
    public static func candidates(_ order: [URL], analyses: [URL: CullAnalysis], bursts: [URL: String],
                                  stars: (URL) -> Int, mark: (URL) -> MediaMark) -> [PickCandidate<URL>] {
        order.map { url in
            let analysis = analyses[url], rating = stars(url)
            return PickCandidate(
                url, mark: mark(url), cameraStars: rating, burst: bursts[url],
                score: analysis.flatMap { $0.analysisFailed ? nil : $0.compositeScore },
                isWeak: analysis.map { $0.issues.contains { $0 != .eyesClosed } } ?? false,
                momentScore: bursts[url] == nil ? nil : analysis.map { BestMoment.score($0, stars: rating) })
        }
    }

    /// The rows of a pile or list, in the order Cull and `media cull list` show them.
    ///
    /// `review` is the review pile's own order when it is known already.
    /// `shown` and `current` are the rows on screen and the picture in view. The one in view keeps its row until the
    /// person moves on, also when it no longer belongs there.
    public static func rows(_ filter: CullFilter, of pictures: [PickCandidate<URL>], analyses: [URL: CullAnalysis],
                            membership: [URL: CullGroup], shown: [PickRow<URL>] = [],
                            current: URL? = nil, review: [PickRow<URL>]? = nil) -> [PickRow<URL>] {
        rows(filter, of: pictures, isBest: { membership[$0]?.bestURL == $0 },
             hasProblem: { analyses[$0].map { $0.analysisFailed || !$0.issues.isEmpty } ?? false },
             shown: shown, current: current, review: review)
    }

    /// As above, for pictures known by any name. The app uses their places in the list, because comparing the files of a
    /// whole shoot on every step takes too long.
    @specialized(where ID == Int)
    public static func rows<ID>(_ filter: CullFilter, of pictures: [PickCandidate<ID>], isBest: (ID) -> Bool,
                                hasProblem: (ID) -> Bool, shown: [PickRow<ID>] = [], current: ID? = nil,
                                review: [PickRow<ID>]? = nil) -> [PickRow<ID>] {
        var rows: [PickRow<ID>]
        if filter == .unreviewed {
            // When the best of a burst is rejected, the next one takes over its place.
            let open = Set(pictures.lazy.filter { $0.mark == .unmarked }.map(\.id))
            let places = shown.map { row in PickRow(id: row.members.first(where: open.contains) ?? row.id, members: row.members) }
            rows = PickOrder.steady(review ?? PickOrder.review(pictures), shown: places, current: current)
        } else if let pile = filter.pile {
            rows = PickOrder.rows(pile, of: pictures)
        } else {
            rows = pictures.filter { picture in
                switch filter {
                case .rejects: picture.mark == .reject
                case .best: isBest(picture.id)
                default: hasProblem(picture.id)
                }
            }.map { PickRow(id: $0.id, members: [$0.id]) }
        }
        guard let current, !rows.contains(where: { $0.members.contains(current) }), pictures.contains(where: { $0.id == current }),
              let place = shown.firstIndex(where: { $0.members.contains(current) }) else { return rows }
        let before = shown[..<place].reversed().lazy.compactMap { row in rows.firstIndex { $0.id == row.id } }.first
        rows.insert(PickRow(id: current, members: [current]), at: before.map { $0 + 1 } ?? 0)
        return rows
    }

    /// The tiles for `rows`. A burst's row is one tile until the person opens it, and then its other pictures follow.
    public static func tiles(_ rows: [PickRow<URL>], bursts: [URL: String], stacksEnabled: Bool,
                             expanded: Set<String>) -> [CullTile] {
        tiles(rows, url: { $0 }, burst: { bursts[$0] }, stacksEnabled: stacksEnabled, expanded: expanded)
    }

    /// As above, for pictures known by any name.
    @specialized(where ID == Int)
    public static func tiles<ID>(_ rows: [PickRow<ID>], url: (ID) -> URL, burst: (ID) -> String?, stacksEnabled: Bool,
                                 expanded: Set<String>) -> [CullTile] {
        var tiles: [CullTile] = []
        tiles.reserveCapacity(rows.count)
        for row in rows {
            let key = burst(row.id)
            guard stacksEnabled, row.members.count > 1, let key else {
                for member in row.members { tiles.append(CullTile(url: url(member), groupKey: key)) }
                continue
            }
            let isExpanded = expanded.contains(key)
            tiles.append(CullTile(url: url(row.id), groupKey: key, memberCount: row.members.count, isStackHead: true,
                                  isExpanded: isExpanded))
            guard isExpanded else { continue }
            for member in row.members.dropFirst() { tiles.append(CullTile(url: url(member), groupKey: key)) }
        }
        return tiles
    }

    /// The place in `tiles`, made from `rows`, of each of `count` pictures known by their places in a list. Nil for one that
    /// has no tile of its own.
    public static func tilePlaces(_ tiles: [CullTile], of rows: [PickRow<Int>], count: Int) -> [Int?] {
        var places = [Int?](repeating: nil, count: count), tile = 0
        for row in rows {
            let isClosed = tiles[tile].isStackHead && !tiles[tile].isExpanded
            for member in row.members.prefix(isClosed ? 1 : row.members.count) {
                places[member] = tile
                tile += 1
            }
        }
        return places
    }

    /// What a mark on `url`, the picture in view, changes. Only a closed burst with its best picture in view is marked
    /// as a whole, and only when it is rejected.
    public static func targets(_ mark: MediaMark, on url: URL, rows: [PickRow<URL>], bursts: [URL: String],
                               stacksEnabled: Bool, expanded: Set<String>) -> [URL] {
        guard let row = rows.first(where: { $0.members.contains(url) }), row.id == url else { return [url] }
        let isOpen = !stacksEnabled || (bursts[url].map(expanded.contains) ?? true)
        return PickOrder.targets(mark, on: row, isOpen: isOpen)
    }

    /// Where to go after five stars or reject on `current`: the next tile the mark did not settle. `settledBurst` is the
    /// burst that five stars settled, in To Review. At the end of the pile it goes back to the first one left.
    public static func nextAfterMarking(_ current: URL, tiles: [CullTile], bursts: [URL: String], marked: Set<URL>,
                                        settledBurst: String?) -> URL? {
        let index = tiles.firstIndex { $0.url == current }
            ?? bursts[current].flatMap { key in tiles.firstIndex { $0.isStackHead && $0.groupKey == key } } ?? 0
        func isLeft(_ tile: CullTile) -> Bool {
            tile.url != current && !marked.contains(tile.url) && (settledBurst == nil || tile.groupKey != settledBurst)
        }
        return (tiles.dropFirst(index + 1).first(where: isLeft) ?? tiles.prefix(index).first(where: isLeft))?.url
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

    /// The picture `step` places after or before `current` in its burst, so ⌥← and ⌥→ walk an open burst as it is drawn.
    /// Pictures that `order` leaves out are skipped. Nil at either end.
    public static func stepInBurst(from current: URL, rows: [PickRow<URL>], group: CullGroup, order: @autoclosure () -> [URL],
                                   step: Int) -> URL? {
        let members = burstMembers(around: current, rows: rows, group: group, order: order())
        guard let index = members.firstIndex(of: current), members.indices.contains(index + step) else { return nil }
        return members[index + step]
    }

    /// A burst's pictures as they are drawn: the best first when the pile shows it as one, otherwise in display order.
    /// `order` is only worked out in the second case.
    public static func burstMembers(around current: URL, rows: [PickRow<URL>], group: CullGroup,
                                    order: @autoclosure () -> [URL]) -> [URL] {
        if let row = rows.first(where: { $0.members.count > 1 && $0.members.contains(current) }) { return row.members }
        let burst = Set(group.members)
        return order().filter(burst.contains)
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

    /// The small label on a tile and over the picture. Nil when nothing is wrong, or nothing is known yet.
    public static func problem(_ analysis: CullAnalysis?) -> String? {
        guard let analysis else { return nil }
        if analysis.analysisFailed { return "Not checked" }
        guard let first = analysis.issues.first else { return nil }
        return analysis.issues.count > 1 ? "\(first.title) +\(analysis.issues.count - 1)" : first.title
    }

    /// A spoken summary for a stack tile, such as "Burst of 5, best shot, five stars".
    public static func stackSummary(count: Int, isBest: Bool, mark: MediaMark) -> String {
        var parts = ["Burst of \(count)"]
        if isBest { parts.append("best shot") }
        switch mark {
        case .pick: parts.append("five stars")
        case .reject: parts.append("rejected")
        case .unmarked: break
        }
        return parts.joined(separator: ", ")
    }

    /// Mark changes for "Five Stars for the Best": the burst's best becomes a pick.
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
