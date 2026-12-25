import Foundation

/// Filters, orders and groups media using facts already collected by the caller.
public enum MediaGrouping {
    public enum Sort: String, CaseIterable, Sendable {
        case name, modified, captured, duration, size, score, burst, interest, moments, stars
    }

    public enum SortDirection: String, CaseIterable, Codable, Hashable, Sendable {
        case ascending, descending
    }

    public struct FolderDefaults: Equatable, Sendable {
        public let sort: Sort
        public let mode: Mode?

        public init(sort: Sort, mode: Mode?) {
            self.sort = sort
            self.mode = mode
        }
    }

    /// Natural default sort direction for each sort key.
    public static func defaultDirection(for order: Sort) -> SortDirection {
        switch order {
        case .name, .captured, .burst:
            return .ascending
        case .modified, .duration, .size, .score, .interest, .moments, .stars:
            return .descending
        }
    }

    /// UI folder-open default (O-16): dated folders default to Captured / Day; undated folders fall back to Name / None.
    public static func defaultOrder(for items: [Item]) -> FolderDefaults {
        let hasCaptureDate = items.contains { $0.captureDate != nil }
        return hasCaptureDate
            ? FolderDefaults(sort: .captured, mode: .day)
            : FolderDefaults(sort: .name, mode: nil)
    }

    /// Partitions items whose capture metadata has not yet arrived while `MediaCatalog` is reading (`UX-095`).
    public static func partitionPendingInfo(
        _ items: [Item],
        isReading: Bool,
        unreadable: Set<URL> = []
    ) -> (ready: [Item], pending: [Item]) {
        guard isReading else { return (items, []) }
        var ready: [Item] = []
        var pending: [Item] = []
        ready.reserveCapacity(items.count)
        for item in items {
            if item.metadata == nil && !unreadable.contains(item.url) {
                pending.append(item)
            } else {
                ready.append(item)
            }
        }
        return (ready, pending)
    }

    public enum MomentFilter: String, CaseIterable, Codable, Hashable, Sendable {
        case hasMoments = "has-moments"
        case noMoments = "no-moments"
        case notAnalyzed = "not-analyzed"
    }

    public enum Mode: String, CaseIterable, Sendable {
        case day, event, camera, orientation
    }

    /// Active conditions are combined with AND and require a known matching value.
    public struct Filter: Equatable, Sendable {
        public let orientation: MediaMetadata.Orientation?
        public let minSeconds: Double?
        public let maxSeconds: Double?
        public let hasAudio: Bool
        public let hdr: Bool
        public let hasLocation: Bool
        public let flag: MediaMetadata.Flag?
        public let moments: MomentFilter?
        /// At least this many stars, five being a pick.
        public let minStars: Int?

        /// Duration bounds are inclusive. A missing bound leaves that end open.
        public init(orientation: MediaMetadata.Orientation? = nil, minSeconds: Double? = nil,
                    maxSeconds: Double? = nil, hasAudio: Bool = false, hdr: Bool = false,
                    hasLocation: Bool = false, flag: MediaMetadata.Flag? = nil,
                    moments: MomentFilter? = nil, minStars: Int? = nil) throws {
            if let minStars, !(1...5).contains(minStars) { throw LuttyError.message("Stars must be from 1 to 5.") }
            if let minSeconds, !minSeconds.isFinite || minSeconds < 0 {
                throw LuttyError.message("Minimum duration must be a finite, nonnegative number of seconds.")
            }
            if let maxSeconds, !maxSeconds.isFinite || maxSeconds < 0 {
                throw LuttyError.message("Maximum duration must be a finite, nonnegative number of seconds.")
            }
            if let minSeconds, let maxSeconds, minSeconds > maxSeconds {
                throw LuttyError.message("Minimum duration must be less than or equal to maximum duration.")
            }
            self.orientation = orientation
            self.minSeconds = minSeconds
            self.maxSeconds = maxSeconds
            self.hasAudio = hasAudio
            self.hdr = hdr
            self.hasLocation = hasLocation
            self.flag = flag
            self.moments = moments
            self.minStars = minStars
        }

        public var isEmpty: Bool {
            orientation == nil && minSeconds == nil && maxSeconds == nil && !hasAudio && !hdr && !hasLocation && flag == nil && moments == nil && minStars == nil
        }

        public func matches(_ item: Item) -> Bool {
            let metadata = item.metadata
            if let orientation {
                guard let size = metadata?.pixelSize, size.width > 0, size.height > 0,
                      metadata?.orientation == orientation else { return false }
            }
            if minSeconds != nil || maxSeconds != nil {
                guard let duration = item.duration,
                      minSeconds.map({ duration >= $0 }) ?? true,
                      maxSeconds.map({ duration <= $0 }) ?? true else { return false }
            }
            if hasAudio, metadata?.audioTracks?.isEmpty != false { return false }
            if hdr, metadata?.transfer?.isHDR != true { return false }
            if let flag, metadata?.flags.contains(flag) != true { return false }
            if let minStars, item.stars < minStars { return false }
            if let moments {
                switch moments {
                case .hasMoments:
                    guard (item.interest?.momentCount ?? 0) > 0 else { return false }
                case .noMoments:
                    guard let interest = item.interest, interest.momentCount == 0 else { return false }
                case .notAnalyzed:
                    guard item.interest == nil, MediaFormats.isVideo(item.url) else { return false }
                }
            }
            return !hasLocation || MediaPlaces.Coordinate(metadata) != nil
        }
    }

    public struct Item: Sendable {
        public let url: URL
        public let modificationDate: Date?
        public let metadata: MediaMetadata?
        public let interest: ClipInterest?
        public let cullScore: Double?
        public let burstGroupID: String?
        public let burstRank: Int?
        /// The stars it shows: five for a pick, else what the camera gave.
        public let stars: Int
        public let cameraClocks: CameraClocks
        fileprivate let name: String
        fileprivate let path: String

        public init(url: URL, modificationDate: Date? = nil, metadata: MediaMetadata? = nil,
                    interest: ClipInterest? = nil, cullScore: Double? = nil,
                    burstGroupID: String? = nil, burstRank: Int? = nil, stars: Int = 0,
                    cameraClocks: CameraClocks = CameraClocks()) {
            self.url = url
            self.modificationDate = modificationDate
            self.metadata = metadata
            self.interest = interest
            self.cullScore = cullScore
            self.burstGroupID = burstGroupID
            self.burstRank = burstRank
            self.stars = stars
            self.cameraClocks = cameraClocks
            name = url.lastPathComponent
            path = url.path
        }

        public var captureDate: Date? { cameraClocks.correctedCaptureDate(for: metadata) }
        fileprivate var duration: Double? {
            guard let duration = metadata?.duration, duration.isFinite, duration >= 0 else { return nil }
            return duration
        }
    }

    public struct Day: Hashable, Sendable {
        public let era: Int
        public let year: Int
        public let month: Int
        public let day: Int
    }

    public struct Group: Sendable {
        public enum Key: Hashable, Sendable {
            case all, undated
            case day(Day)
            /// The first file in the event in capture order.
            case event(first: URL)
            case camera(make: String?, model: String?)
            case orientation(MediaMetadata.Orientation?)
        }

        public let key: Key
        public let items: [Item]
        public var count: Int { items.count }
        public var seconds: Double { items.reduce(0) { $0 + ($1.duration ?? 0) } }
    }

    /// A deterministic 2 km place section with an optional rounded cluster centre.
    ///
    /// Kept separate from `Group.Key` until the app and CLI wiring slices extend their exhaustive
    /// `Mode` / `Group.Key` switches.
    public struct PlaceGroup: Sendable {
        public enum Key: Hashable, Sendable {
            /// Uniquely identifies a located cluster by its rounded centre and canonical cluster anchor,
            /// keeping distinct clusters separate even when their rounded centroids coincide.
            case place(center: MediaPlaces.RoundedCoordinate, anchor: MediaPlaces.Coordinate)
            case unlocated
        }

        public let key: Key
        /// The rounded cluster centre for located groups, or nil for `.unlocated`.
        public let center: MediaPlaces.RoundedCoordinate?
        public let items: [Item]
        public var count: Int { items.count }
        public var seconds: Double { items.reduce(0) { $0 + ($1.duration ?? 0) } }

        /// Returns the saved place name when known, coordinate fallback when unnamed,
        /// or `"No location"` for `.unlocated`.
        public func title(savedNames: MediaPlaces.SavedNames = .init()) -> String {
            switch key {
            case .place(let center, _):
                return MediaPlaces.displayName(for: center, savedNames: savedNames)
            case .unlocated:
                return MediaPlaces.noLocationTitle
            }
        }
    }

    /// A burst-stack section (`Group by: Stacks`, UX-282).
    ///
    /// Kept separate from `Group.Key` until CLI switches extend `Mode` / `Group.Key`.
    public struct StackGroup: Sendable {
        public enum Key: Hashable, Sendable {
            case burst(id: String, bestURL: URL)
            case singles
        }

        public let key: Key
        public let items: [Item]
        public var count: Int { items.count }
        public var seconds: Double { items.reduce(0) { $0 + ($1.duration ?? 0) } }
    }

    /// Modified sorts newest first. Duration, size, score, interest and moments sort largest/highest first.
    /// Captured sorts oldest first, followed by undated items in file creation order. Missing values sort last.
    /// Passing `direction` overrides the key's natural direction while keeping missing values last.
    public static func sort(_ items: [Item], by order: Sort, direction: SortDirection? = nil) -> [Item] {
        let resolvedDirection = direction ?? defaultDirection(for: order)
        let descending = resolvedDirection == .descending
        return items.sorted { left, right in
            let primaryOrder = compare(left, right, by: order, descending: descending)
            if primaryOrder != .orderedSame { return primaryOrder == .orderedAscending }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            if nameOrder != .orderedSame {
                return (order == .name && descending) ? (nameOrder == .orderedDescending) : (nameOrder == .orderedAscending)
            }
            return left.path.utf8.lexicographicallyPrecedes(right.path.utf8)
        }
    }

    /// Sections normally follow first appearance in the requested sort order. Event sections
    /// follow capture order, with their members displayed in the requested sort order.
    /// Pass the host's time zone as `fallbackTimeZone` for captures without a source offset.
    /// With no grouping mode, captured sort still gives undated items their own section.
    public static func group(_ items: [Item], by mode: Mode?, sortedBy order: Sort,
                             direction: SortDirection? = nil,
                             fallbackTimeZone: TimeZone) -> [Group] {
        if mode == .event { return events(items, sortedBy: order, direction: direction) }

        var keys: [Group.Key] = []
        var members: [Group.Key: [Item]] = [:]
        var trailingKey: Group.Key?
        for item in sort(items, by: order, direction: direction) {
            let key = groupKey(for: item, by: mode, sort: order, fallbackTimeZone: fallbackTimeZone)
            if members[key] == nil {
                switch key {
                case .undated, .camera(make: nil, model: nil), .orientation(nil): trailingKey = key
                default: keys.append(key)
                }
            }
            members[key, default: []].append(item)
        }
        if let trailingKey { keys.append(trailingKey) }
        return keys.map { key in
            let items = members[key, default: []]
            return Group(key: key, items: key == .undated && order != .captured ? sort(items, by: .captured) : items)
        }
    }

    /// Groups items into deterministic 2 km place clusters, with unlocated items in a trailing
    /// `.unlocated` group. Cluster membership and rounded centres are independent of `order`, and
    /// distinct clusters remain separate even when their rounded centroids coincide; section order
    /// follows first appearance in `sort(items, by: order, direction: direction)`, and members within
    /// each group stay in the requested sort order.
    public static func placeGroups(
        _ items: [Item],
        sortedBy order: Sort,
        direction: SortDirection? = nil,
        radiusKilometers: Double = MediaPlaces.clusterRadiusKilometers
    ) -> [PlaceGroup] {
        let ordered = sort(items, by: order, direction: direction)
        let clusters = MediaPlaces.cluster(ordered, radiusKilometers: radiusKilometers) {
            MediaPlaces.Coordinate($0.metadata)
        }

        var clusterIndexByItemIndex: [Int: Int] = [:]
        clusterIndexByItemIndex.reserveCapacity(ordered.count)
        for (clusterIndex, cluster) in clusters.enumerated() {
            for index in cluster.memberIndices {
                clusterIndexByItemIndex[index] = clusterIndex
            }
        }

        var clusterIndicesInAppearanceOrder: [Int] = []
        var membersByClusterIndex: [Int: [Item]] = [:]
        var unlocated: [Item] = []

        for (index, item) in ordered.enumerated() {
            if let clusterIndex = clusterIndexByItemIndex[index] {
                if membersByClusterIndex[clusterIndex] == nil {
                    clusterIndicesInAppearanceOrder.append(clusterIndex)
                }
                membersByClusterIndex[clusterIndex, default: []].append(item)
            } else {
                unlocated.append(item)
            }
        }

        var result = clusterIndicesInAppearanceOrder.map { clusterIndex in
            let cluster = clusters[clusterIndex]
            return PlaceGroup(
                key: .place(center: cluster.center, anchor: cluster.anchor),
                center: cluster.center,
                items: membersByClusterIndex[clusterIndex, default: []]
            )
        }
        if !unlocated.isEmpty {
            result.append(PlaceGroup(key: .unlocated, center: nil, items: unlocated))
        }
        return result
    }

    /// Groups items by Cull burst stacks (`Group by: Stacks`, UX-282), with ungrouped items in a trailing
    /// `.singles` section. Section order follows first appearance in `sort(items, by: order, direction: direction)`.
    public static func stackGroups(
        _ items: [Item],
        groups: [CullGroup],
        sortedBy order: Sort,
        direction: SortDirection? = nil
    ) -> [StackGroup] {
        let ordered = sort(items, by: order, direction: direction)
        let membership = CullBrowsing.membership(groups)
        var groupKeysInOrder: [String] = []
        var groupByKey: [String: CullGroup] = [:]
        var membersByKey: [String: [Item]] = [:]
        var singles: [Item] = []

        for item in ordered {
            if let group = membership[item.url] {
                let key = CullBrowsing.groupKey(group)
                if membersByKey[key] == nil {
                    groupKeysInOrder.append(key)
                    groupByKey[key] = group
                }
                membersByKey[key, default: []].append(item)
            } else {
                singles.append(item)
            }
        }

        var result: [StackGroup] = []
        result.reserveCapacity(groupKeysInOrder.count + 1)
        for key in groupKeysInOrder {
            guard let group = groupByKey[key], var members = membersByKey[key] else { continue }
            if order == .burst {
                let rankMap = Dictionary(uniqueKeysWithValues: group.members.enumerated().map { ($1, $0) })
                let descending = (direction ?? defaultDirection(for: .burst)) == .descending
                members.sort { lhs, rhs in
                    let lr = rankMap[lhs.url] ?? .max
                    let rr = rankMap[rhs.url] ?? .max
                    if lr != rr { return descending ? lr > rr : lr < rr }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
            result.append(StackGroup(key: .burst(id: key, bestURL: group.bestURL), items: members))
        }
        if !singles.isEmpty {
            result.append(StackGroup(key: .singles, items: singles))
        }
        return result
    }

    private static func groupKey(for item: Item, by mode: Mode?, sort: Sort,
                                 fallbackTimeZone: TimeZone) -> Group.Key {
        switch mode {
        case .day:
            guard let date = item.captureDate else { return .undated }
            let sourceOffset = item.metadata?.utcOffsetSeconds
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = sourceOffset.flatMap { TimeZone(secondsFromGMT: $0) } ?? fallbackTimeZone
            let components = calendar.dateComponents([.era, .year, .month, .day], from: date)
            guard let era = components.era, let year = components.year,
                  let month = components.month, let day = components.day else { return .undated }
            return .day(Day(era: era, year: year, month: month, day: day))
        case .camera:
            return .camera(make: item.metadata?.make, model: item.metadata?.model)
        case .orientation:
            return .orientation(item.metadata?.orientation)
        case .event, nil:
            return sort == .captured && item.captureDate == nil ? .undated : .all
        }
    }

    private static func events(_ items: [Item], sortedBy order: Sort, direction: SortDirection? = nil) -> [Group] {
        let chronological = sort(items, by: .captured, direction: .ascending)
        let undatedStart = chronological.firstIndex { $0.captureDate == nil } ?? chronological.endIndex
        var result: [Group] = []
        var start = chronological.startIndex
        for index in chronological[..<undatedStart].indices.dropFirst() {
            if startsNewEvent(after: chronological[index - 1], at: chronological[index]) {
                result.append(event(chronological[start..<index], sortedBy: order, direction: direction))
                start = index
            }
        }
        if start < undatedStart {
            result.append(event(chronological[start..<undatedStart], sortedBy: order, direction: direction))
        }
        let resolvedDirection = direction ?? defaultDirection(for: order)
        if order == .captured, resolvedDirection == .descending {
            result.reverse()
        }
        if undatedStart < chronological.endIndex {
            let undated = Array(chronological[undatedStart...])
            let orderedUndated = (order == .captured && resolvedDirection == .descending)
                ? sort(undated, by: .captured, direction: .descending)
                : undated
            result.append(Group(key: .undated, items: orderedUndated))
        }
        return result
    }

    private static func event(_ items: ArraySlice<Item>, sortedBy order: Sort, direction: SortDirection? = nil) -> Group {
        let members = Array(items)
        let resolvedDirection = direction ?? defaultDirection(for: order)
        let alreadySorted = order == .captured && resolvedDirection == .ascending
        return Group(key: .event(first: members[0].url),
                     items: alreadySorted ? members : sort(members, by: order, direction: resolvedDirection))
    }

    private static let eventGap: TimeInterval = 3 * 60 * 60
    private static let eventDistanceKilometers = 25.0

    private static func startsNewEvent(after previous: Item, at current: Item) -> Bool {
        guard let previousDate = previous.captureDate, let currentDate = current.captureDate else { return false }
        if currentDate.timeIntervalSince(previousDate) > eventGap { return true }
        guard let from = MediaPlaces.Coordinate(previous.metadata),
              let to = MediaPlaces.Coordinate(current.metadata) else { return false }
        return !MediaPlaces.isWithinDistance(from, to, kilometers: eventDistanceKilometers)
    }

    private static func compare(_ left: Item, _ right: Item, by order: Sort, descending: Bool) -> ComparisonResult {
        switch order {
        case .name:
            return .orderedSame
        case .modified:
            return compare(finiteDate(left.modificationDate), finiteDate(right.modificationDate), descending: descending)
        case .captured:
            if left.captureDate == nil, right.captureDate == nil {
                return compare(finiteDate(left.metadata?.fileCreationDate), finiteDate(right.metadata?.fileCreationDate),
                               descending: descending)
            }
            return compare(left.captureDate, right.captureDate, descending: descending)
        case .duration:
            return compare(left.duration, right.duration, descending: descending)
        case .size:
            return compare(fileSize(left.metadata), fileSize(right.metadata), descending: descending)
        case .score:
            let leftScore = finiteScore(left.cullScore) ?? positiveInterest(left.interest)
            let rightScore = finiteScore(right.cullScore) ?? positiveInterest(right.interest)
            let primary = compare(leftScore, rightScore, descending: descending)
            if primary != .orderedSame { return primary }
            return compare(positiveMomentCount(left.interest), positiveMomentCount(right.interest), descending: descending)
        case .burst:
            let groupOrder = compare(left.burstGroupID, right.burstGroupID, descending: descending)
            if groupOrder != .orderedSame { return groupOrder }
            let rankOrder = compare(left.burstRank, right.burstRank, descending: descending)
            if rankOrder != .orderedSame { return rankOrder }
            return compare(finiteScore(left.cullScore), finiteScore(right.cullScore), descending: true)
        case .interest:
            let leftScore = positiveInterest(left.interest)
            let rightScore = positiveInterest(right.interest)
            let primary = compare(leftScore, rightScore, descending: descending)
            if primary != .orderedSame { return primary }
            return compare(positiveMomentCount(left.interest), positiveMomentCount(right.interest), descending: descending)
        case .stars:
            // No stars is a missing value, so it comes last in either direction.
            return compare(left.stars > 0 ? left.stars : nil, right.stars > 0 ? right.stars : nil, descending: descending)
        case .moments:
            let leftCount = positiveMomentCount(left.interest)
            let rightCount = positiveMomentCount(right.interest)
            let primary = compare(leftCount, rightCount, descending: descending)
            if primary != .orderedSame { return primary }
            return compare(positiveInterest(left.interest), positiveInterest(right.interest), descending: descending)
        }
    }

    private static func finiteScore(_ score: Double?) -> Double? {
        guard let score, score.isFinite, score >= 0 else { return nil }
        return score
    }

    private static func positiveInterest(_ interest: ClipInterest?) -> Double? {
        guard let value = interest?.interest, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func positiveMomentCount(_ interest: ClipInterest?) -> Int? {
        guard let count = interest?.momentCount, count > 0 else { return nil }
        return count
    }

    private static func finiteDate(_ date: Date?) -> Date? {
        guard let date, date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return date
    }

    private static func fileSize(_ metadata: MediaMetadata?) -> Int64? {
        guard let size = metadata?.fileSize, size >= 0 else { return nil }
        return size
    }

    private static func compare<Value: Comparable>(_ left: Value?, _ right: Value?,
                                                    descending: Bool = false) -> ComparisonResult {
        switch (left, right) {
        case let (left?, right?) where left != right:
            return (descending ? left > right : left < right) ? .orderedAscending : .orderedDescending
        case (_?, nil):
            return .orderedAscending
        case (nil, _?):
            return .orderedDescending
        default:
            return .orderedSame
        }
    }
}
