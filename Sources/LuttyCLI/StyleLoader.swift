import Foundation
import LuttyCore
import os

/// Keeps recently used table LUTs, so that a batch does not read and hash the same file for every item.
enum StyleLoader {
    /// A style takes its name from the path as given, so a symlink and its target are different entries.
    private struct Key: Equatable {
        let path: String
        let source: SourceFingerprint
    }

    private static let limit = 16
    private static let loaded = OSAllocatedUnfairLock(initialState: [(key: Key, style: Cube)]())

    static func load(_ file: URL, library: [URL]) throws -> Cube {
        let key = SourceFingerprint(file).map { Key(path: file.path, source: $0) }
        if let key, let style = loaded.withLock({ entries in entries.first { $0.key == key }?.style }) { return style }
        let style = try Cube(file: file, library: library)
        // A preset also depends on the LUTs that it finds in the library, so only self-contained tables are kept.
        if let key, style.canBeTechnical, SourceFingerprint(file) == key.source {
            loaded.withLock { entries in
                entries.removeAll { $0.key.path == key.path }
                entries.append((key, style))
                if entries.count > limit { entries.removeFirst() }
            }
        }
        return style
    }
}
