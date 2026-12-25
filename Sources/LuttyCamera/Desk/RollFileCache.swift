import Foundation
import LuttyFoundation

/// Where Lutty keeps what it knows about a camera between runs.
public enum CameraFolders {
    /// The folder named by `variable`, or Lutty's own inside `parent`. A pretend camera never writes to the person's own.
    public static func base(_ variable: String, or parent: URL,
                     environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment[variable], !path.isEmpty { return URL(filePath: path) }
        if environment["LUTTY_CAMERA"] != nil { return .temporaryDirectory.appending(path: "Lutty Pretend Camera") }
        return parent.appending(path: "Lutty")
    }
}

/// Files fetched from a camera, kept in a private folder so a second look is immediate.
///
/// macOS may empty it at any time. The files are copies, and the card still holds the originals.
public final class RollFileCache: Sendable {
    /// Files used this recently are kept even above the limit, because something may still be reading them.
    static let grace: TimeInterval = 600

    let root: URL
    private let limit: UInt64?
    private let flights = SingleFlightGroup<String, URL>()

    /// Without a `limit`, the disk's free space decides.
    public init(root: URL, limit: UInt64? = nil) {
        self.root = root
        self.limit = limit
    }

    /// `LUTTY_CACHE_DIR` moves it, as for Lutty's other caches.
    public static let standard: RollFileCache = {
        RollFileCache(root: CameraFolders.base("LUTTY_CACHE_DIR", or: .cachesDirectory).appending(path: "Camera Roll"))
    }()

    /// 20 GB or a fifth of the free space, whichever is less, and never so much that less than 10 GB stays free. What the
    /// cache holds already counts as free, because it can go at any time.
    static func budget(free: UInt64, used: UInt64) -> UInt64 {
        let room = free + used, kept: UInt64 = 10_000_000_000
        return min(20_000_000_000, room / 5, room - min(room, kept))
    }

    private func budget(used: UInt64) -> UInt64 {
        limit ?? Self.budget(free: VolumeSpace.availableBytes(for: root).map { UInt64(clamping: $0) } ?? 0, used: used)
    }

    private func folder(_ item: RollItem.ID) -> URL {
        // IDs come from file names on the camera, so nothing in one may act as a path.
        let name = String(item.map { $0.isLetter || $0.isNumber || "-_#".contains($0) ? $0 : "_" }.prefix(120))
        return root.appending(path: name, directoryHint: .isDirectory)
    }

    /// The cached file, if it is complete. Without a `size`, any non-empty file with its name is complete.
    func existing(_ item: RollItem.ID, name: String, size: UInt64?) -> URL? {
        let url = folder(item).appending(path: name)
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              size.map({ info.st_size >= 0 && UInt64(info.st_size) == $0 }) ?? (info.st_size > 0) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder(item).path(percentEncoded: false))
        return url
    }

    /// The cached file, fetched by `fetch` into the folder it is given if needed. Requests for one file share one fetch.
    func file(_ item: RollItem.ID, name: String, size: UInt64?, priority: TaskPriority = .userInitiated,
              fetch: @escaping @Sendable (URL) async throws -> URL) async throws -> URL {
        if let known = existing(item, name: name, size: size) { return known }
        return try await flights.run(key: "\(item)/\(name)", priority: priority) { [self] in
            if let known = existing(item, name: name, size: size) { return known }
            let folder = folder(item)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch { throw CameraError.card("Lutty's camera cache cannot be written: \(error.localizedDescription)") }
            // A file with the right name and the wrong size is from another card. It would make the copy `name (2)`.
            try? FileManager.default.removeItem(at: folder.appending(path: name))
            let url = try await fetch(folder)
            trim()
            return url
        }
    }

    /// Removes the items used longest ago until the rest fits.
    func trim(now: Date = Date()) { makeRoom(now: now) }

    /// Makes room for `bytes` more, without touching `keeping`. False when they do not fit even then.
    @discardableResult
    func makeRoom(for bytes: UInt64 = 0, keeping: Set<RollItem.ID> = [], now: Date = Date()) -> Bool {
        let kept = Set(keeping.map { folder($0).lastPathComponent })
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var items = folders.map { folder -> (url: URL, used: Date, bytes: UInt64) in
            let inside = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return (folder, (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast,
                    inside.reduce(0) { $0 + UInt64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
        }
        var total = items.reduce(0) { $0 + $1.bytes }
        let budget = budget(used: total)
        items.sort { $0.used < $1.used }
        for item in items where total + bytes > budget && now.timeIntervalSince(item.used) > Self.grace {
            guard !kept.contains(item.url.lastPathComponent), (try? files.removeItem(at: item.url)) != nil else { continue }
            total -= item.bytes
        }
        return total + bytes <= budget
    }
}
