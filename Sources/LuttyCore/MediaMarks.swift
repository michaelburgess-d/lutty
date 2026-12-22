import Foundation

/// Pure value store for Pick/Reject triage marks keyed by standardized file path (plan 51).
///
/// Only non-`.unmarked` entries are stored so the persisted representation stays compact and
/// wire-compatible with `LibrarySnapshot.marks: [String: MediaMark]?`.
public struct MediaMarkTable: Equatable, Sendable {
    public struct PendingRelink: Equatable, Sendable {
        public let source: String
        public let destination: String
        public let mark: MediaMark

        public init(source: String, destination: String, mark: MediaMark) {
            self.source = source
            self.destination = destination
            self.mark = mark
        }
    }

    public struct MigrationResult: Equatable, Sendable {
        public let table: MediaMarkTable
        public let libraryChanged: Bool
        public let shouldClearLegacyStore: Bool
    }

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

    /// Nil when empty so optional library fields omit empty state, preserving older snapshot shapes.
    public var persistedMarks: [String: MediaMark]? {
        storage.isEmpty ? nil : storage
    }

    public func mark(for url: URL) -> MediaMark {
        // Tiles and counts ask for every file; an unmarked library must not pay for standardising each path.
        storage.isEmpty ? .unmarked : storage[Self.pathKey(for: url)] ?? .unmarked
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

    /// Loads marks from `libraryMarks`, performing a one-time migration from `legacyMarks` when migration has not
    /// yet completed. If `libraryMarks` already exists (for example, because the legacy store was unreadable on
    /// first launch and later became readable), any legacy entries for paths absent from the library are merged
    /// before clearing the legacy store; library entries win on conflicting paths.
    /// Any legacy `pendingRelinks` left by a pre-migration relink are also resolved.
    public static func loadAndMigrate(
        libraryMarks: [String: MediaMark]?,
        legacyMarks: [String: MediaMark]?,
        legacyAlreadyMigrated: Bool,
        pendingRelinks: [PendingRelink] = []
    ) -> MigrationResult {
        let legacyHasEntries = !(legacyMarks?.isEmpty ?? true)
        var table: MediaMarkTable
        var libraryChanged = !pendingRelinks.isEmpty
        let shouldClearLegacyStore: Bool

        if let libraryMarks {
            table = MediaMarkTable(libraryMarks)
            if !legacyAlreadyMigrated, let legacyMarks {
                let legacyTable = MediaMarkTable(legacyMarks)
                var mergedAny = false
                for (key, mark) in legacyTable.storage where table.storage[key] == nil {
                    table.storage[key] = mark
                    mergedAny = true
                }
                if mergedAny { libraryChanged = true }
                shouldClearLegacyStore = true
            } else {
                shouldClearLegacyStore = legacyHasEntries
            }
        } else if legacyAlreadyMigrated {
            table = MediaMarkTable()
            shouldClearLegacyStore = legacyHasEntries
        } else {
            table = MediaMarkTable(legacyMarks)
            let migratedAny = !table.isEmpty
            if migratedAny { libraryChanged = true }
            shouldClearLegacyStore = migratedAny || legacyHasEntries
        }

        for move in pendingRelinks {
            let sourceKey = pathKey(forPath: move.source)
            let destinationKey = pathKey(forPath: move.destination)
            guard sourceKey != destinationKey,
                  table.storage[sourceKey] == move.mark,
                  table.storage[destinationKey] == nil else { continue }
            table.storage[sourceKey] = nil
            table.storage[destinationKey] = move.mark
        }

        return MigrationResult(
            table: table,
            libraryChanged: libraryChanged,
            shouldClearLegacyStore: shouldClearLegacyStore
        )
    }

    public static func historyLabel(for mark: MediaMark) -> String {
        switch mark {
        case .pick: "Mark Pick"
        case .reject: "Mark Reject"
        case .unmarked: "Clear Mark"
        }
    }

    public static func coalescingKey(for url: URL) -> String {
        "mark:\(pathKey(for: url))"
    }

    public static func pathKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    public static func pathKey(forPath path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
