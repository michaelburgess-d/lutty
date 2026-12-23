import Foundation
import LuttyFoundation

/// Pure value store for five-star and reject marks keyed by standardized file path (plan 51).
///
/// Only non-`.unmarked` entries are stored so the persisted representation stays compact and
/// wire-compatible with `LibrarySnapshot.marks: [String: MediaMark]?`.
public struct MediaMarkTable: Equatable, Sendable {
    private var storage: [String: MediaMark] = [:]

    public init(_ raw: [String: MediaMark]? = nil) {
        guard let raw else { return }
        var normalized: [String: MediaMark] = [:]
        var canonicalKeys: Set<String> = []
        for key in raw.keys.sorted() {
            guard let mark = raw[key], mark != .unmarked else { continue }
            let canonical = Self.pathKey(forPath: key)
            if key == canonical {
                normalized[canonical] = mark
                canonicalKeys.insert(canonical)
            } else if !canonicalKeys.contains(canonical) {
                normalized[canonical] = mark
            }
        }
        storage = normalized
    }

    public var isEmpty: Bool { storage.isEmpty }
    public var count: Int { storage.count }
    public var dictionary: [String: MediaMark] { storage }

    /// Nil when empty so optional library fields omit empty state.
    public var persistedMarks: [String: MediaMark]? {
        storage.isEmpty ? nil : storage
    }

    public func mark(for url: URL) -> MediaMark {
        // Tiles and counts ask for every file; an unmarked library must not pay for standardising each path.
        storage.isEmpty ? .unmarked : storage[Self.pathKey(for: url)] ?? .unmarked
    }

    /// The marks of many files at once, by their `pathKey`. Reading a path from a URL costs far more than the lookup.
    public func marks(forKeys keys: [String]) -> [MediaMark] {
        storage.isEmpty ? Array(repeating: .unmarked, count: keys.count) : keys.map { storage[$0] ?? .unmarked }
    }

    public func mark(forPath path: String) -> MediaMark {
        storage.isEmpty ? .unmarked : storage[Self.pathKey(forPath: path)] ?? .unmarked
    }

    /// Applies each mark in `changes` and returns the previous mark for every URL whose mark changed.
    /// Returns an empty dictionary when no mark changes.
    @discardableResult
    public mutating func applyMarks(_ changes: [URL: MediaMark]) -> [URL: MediaMark] {
        guard !changes.isEmpty else { return [:] }
        var updated = storage
        var previous: [URL: MediaMark] = [:]
        for url in changes.keys.sorted(by: { $0.path < $1.path }) {
            guard let newMark = changes[url] else { continue }
            let key = Self.pathKey(for: url)
            let oldMark = storage[key] ?? .unmarked
            updated[key] = newMark == .unmarked ? nil : newMark
            if oldMark != newMark {
                previous[url] = oldMark
            } else {
                previous[url] = nil
            }
        }
        guard updated != storage else { return [:] }
        storage = updated
        return previous
    }

    /// Moves a mark when a missing file is relinked to `replacement`. Leaves both untouched if
    /// `replacement` already has a mark or `old` is unmarked.
    @discardableResult
    public mutating func relink(from old: URL, to replacement: URL) -> Bool {
        let sourceKey = Self.pathKey(for: old)
        let destinationKey = Self.pathKey(for: replacement)
        guard sourceKey != destinationKey,
              let mark = storage[sourceKey],
              storage[destinationKey] == nil else { return false }
        storage[sourceKey] = nil
        storage[destinationKey] = mark
        return true
    }

    public static func historyLabel(for mark: MediaMark) -> String {
        switch mark {
        case .pick: "Five Stars"
        case .reject: "Reject"
        case .unmarked: "Clear Stars"
        }
    }

    public static func coalescingKey(for url: URL) -> String {
        "mark:\(pathKey(for: url))"
    }

    public static func pathKey(for url: URL) -> String {
        // Every tile and count asks for this, and nearly every path is already standard.
        CanonicalPath.standardized(url.path)
    }

    public static func pathKey(forPath path: String) -> String {
        CanonicalPath.standardized(path)
    }
}
