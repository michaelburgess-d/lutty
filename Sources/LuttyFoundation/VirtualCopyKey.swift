import Foundation
import os

/// The path that stands for a virtual copy: its file's path with `::lutty-vc=<uuid>` before the extension, so that
/// `/Shoot/A.jpg` has copies such as `/Shoot/A::lutty-vc=….jpg`. Nothing is ever at that path. Whatever opens the file
/// uses `sourcePath`; whatever keeps something for the item, such as its edit or mark, uses the path as it is. The folder
/// and the extension stay right either way.
public enum VirtualCopyKey {
    private static let marker = "::lutty-vc="

    public static func path(copying source: String, id: UUID) -> String {
        let name = source.lastIndex(of: "/").map(source.index(after:)) ?? source.startIndex
        let dot = source.lastIndex(of: ".").flatMap { $0 > name ? $0 : nil } ?? source.endIndex
        return "\(source[..<dot])\(marker)\(id.uuidString.lowercased())\(source[dot...])"
    }

    /// Nil for a real file, including one whose name only looks a little like a copy's.
    public static func parts(of path: String) -> (source: String, id: UUID)? {
        guard let found = path.range(of: marker, options: .backwards),
              let end = path.index(found.upperBound, offsetBy: 36, limitedBy: path.endIndex),
              let id = UUID(uuidString: String(path[found.upperBound..<end])) else { return nil }
        let source = "\(path[..<found.lowerBound])\(path[end...])"
        return self.path(copying: source, id: id) == path ? (source, id) : nil
    }

    public static func isCopy(_ path: String) -> Bool { parts(of: path) != nil }

    /// The file on disk that `path` stands for, which is `path` itself unless it is a copy's.
    public static func sourcePath(of path: String) -> String { parts(of: path)?.source ?? path }

    /// The path `path` moves to when `old` is relinked to `new`, or nil when `path` is neither `old` nor a copy of it.
    public static func relinkedPath(for path: String, from old: String, to new: String) -> String? {
        if path == old { return new }
        guard let parts = parts(of: path), parts.source == old else { return nil }
        return self.path(copying: new, id: parts.id)
    }

    /// `relinkedPath(for:from:to:)` for file URLs.
    public static func relinkedURL(for url: URL, from old: URL, to new: URL) -> URL? {
        relinkedPath(for: url.path, from: old.path, to: new.path).map(URL.init(fileURLWithPath:))
    }

    /// The real files behind `urls`, in order, each once.
    public static func mediaFiles(of urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        return urls.compactMap { url in
            let file = url.mediaFile
            let key = CanonicalPath.standardized(file.path)
            return seen.insert(key).inserted ? file : nil
        }
    }
}

public extension URL {
    /// The file on disk to open for this item, which is the item itself unless it is a virtual copy.
    var mediaFile: URL {
        guard isFileURL, let copy = VirtualCopyKey.parts(of: path) else { return self }
        return URL(fileURLWithPath: copy.source)
    }
}

/// The names of the virtual copies in the open project, for whatever shows or exports an item and has only its URL.
public enum VirtualCopyNames {
    private static let names = OSAllocatedUnfairLock(initialState: [String: String]())

    private static func key(for copy: String) -> String {
        let standardized = CanonicalPath.standardized(copy)
        let isAlias = ["/private/var/", "/private/tmp/", "/private/etc/"].contains { standardized.hasPrefix($0) }
        return isAlias ? String(standardized.dropFirst("/private".count)) : standardized
    }

    public static func set(_ name: String, for copy: String) { names.withLock { $0[key(for: copy)] = name } }
    package static func name(of copy: String) -> String { names.withLock { $0[key(for: copy)] } ?? "Copy" }
}

public extension URL {
    /// The item's name as shown: `A.jpg`, or `A.jpg · Mono` for a virtual copy.
    var itemName: String {
        guard let copy = VirtualCopyKey.parts(of: path) else { return lastPathComponent }
        return "\(URL(fileURLWithPath: copy.source).lastPathComponent) · \(VirtualCopyNames.name(of: path))"
    }

    /// What an exported file's name starts with: `A`, or `A - Mono` for a virtual copy.
    var itemStem: String {
        guard let copy = VirtualCopyKey.parts(of: path) else { return deletingPathExtension().lastPathComponent }
        return "\(URL(fileURLWithPath: copy.source).deletingPathExtension().lastPathComponent) - \(VirtualCopyNames.name(of: path))"
    }
}
