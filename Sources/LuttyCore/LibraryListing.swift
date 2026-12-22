import Foundation

/// The library list's immediate order and position lookups, for hosts that ask many times about one list.
public enum LibraryListing {
    /// Name order, or newest first when `modified` is given, with undated files last. Files that compare equal keep
    /// their order in `urls`, so filtering the result equals sorting the filtered files.
    public static func scanOrder(_ urls: [URL], modified: [URL: Date]? = nil) -> [URL] {
        // `lastPathComponent` allocates, so read it once per file rather than twice per comparison.
        let entries = urls.map { url in
            (url: url, name: url.lastPathComponent, date: modified.map { $0[url] ?? .distantPast })
        }
        return entries.sorted { left, right in
            if let a = left.date, let b = right.date, a != b { return a > b }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }.map(\.url)
    }
}

/// First positions of the items in the last few lists asked about. Entries are matched by the list itself, so a
/// changed list is never answered from an old one; comparing a list with itself costs nothing.
public struct ListPositionCache<Item: Hashable> {
    private var entries: [(items: [Item], positions: [Item: Int])] = []
    private let limit: Int

    public init(limit: Int = 4) {
        self.limit = max(1, limit)
    }

    public mutating func positions(in items: [Item]) -> [Item: Int] {
        if let hit = entries.first(where: { $0.items == items }) { return hit.positions }
        var positions: [Item: Int] = [:]
        positions.reserveCapacity(items.count)
        for (index, item) in items.enumerated() where positions[item] == nil { positions[item] = index }
        if entries.count >= limit { entries.removeFirst() }
        entries.append((items, positions))
        return positions
    }
}
