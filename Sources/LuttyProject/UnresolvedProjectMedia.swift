import Foundation
import LuttyFoundation

/// What scanning the linked folder again does to the Media Tray.
public enum LinkedFolderMedia {
    /// The files in `tray` that didn't come from the folder, so scanning it again must not remove them. The folder only
    /// has a say over what its last scan found, and over files directly in its reach that have since been deleted.
    ///
    /// - Parameter foundBefore: what the last scan of the folder found.
    public static func looseFiles(
        in tray: [URL],
        foundBefore: Set<URL>,
        folder: URL,
        recursive: Bool,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [URL] {
        let folderPath = LibraryPathKey.normalizedFolderPath(folder.path)
        var seen = foundBefore
        return tray.filter { file in
            guard seen.insert(file).inserted else { return false }
            let isInReach = recursive
                ? LibraryPathKey.isDescendant(filePath: file.path, ofFolderPath: folderPath)
                : LibraryPathKey.parentDirectoryPath(forFilePath: file.path) == folderPath
            return !isInReach || exists(file)
        }
    }
}

/// Files a project lists that aren't in the Media Tray: the ones that couldn't be found when it was opened, and the
/// ones still being added. A save that only looked at the tray would drop them from the project, with the bookmark
/// and fingerprint needed to find them again.
public struct UnresolvedProjectMedia: Equatable, Sendable {
    private var missing: [String] = []
    private var loading: Set<String> = []
    private var folder: String?

    /// A project with nothing outstanding.
    public init() {}

    /// - Parameter folder: the linked folder being scanned, when there is one.
    public init(resolved: [ResolvedMediaRef], folder: URL? = nil) {
        for item in resolved {
            if let url = item.resolvedURL {
                loading.insert(LibraryPathKey.normalizedFilePath(url.path))
            } else {
                addMissing(LibraryPathKey.normalizedFilePath(item.updatedRef.absolutePath))
            }
        }
        self.folder = folder.map { LibraryPathKey.normalizedFolderPath($0.path) }
    }

    /// Files that can't be found, in project order.
    public var missingURLs: [URL] { missing.map { URL(fileURLWithPath: $0) } }

    public var isLoading: Bool { !loading.isEmpty }

    /// Files that were found but aren't in the tray yet.
    public var loadingURLs: [URL] { loading.sorted().map { URL(fileURLWithPath: $0) } }

    /// Whether the project must go on listing this file although it isn't in the tray.
    public func keeps(_ path: String) -> Bool {
        let key = LibraryPathKey.normalizedFilePath(path)
        return loading.contains(key) || missing.contains(key)
    }

    /// Everything that could be added has been. A file that still isn't in the tray counts as missing.
    public mutating func finishLoading(present: [URL]) {
        guard isLoading else { return }
        let left = loading.subtracting(present.map { LibraryPathKey.normalizedFilePath($0.path) })
        loading = []
        for path in left.sorted() { addMissing(path) }
    }

    /// Files that are in the tray, so they aren't missing any more: a disk was connected, or a file was put back.
    public mutating func found(_ files: [URL]) {
        guard !missing.isEmpty else { return }
        let present = Set(files.map { LibraryPathKey.normalizedFilePath($0.path) })
        missing.removeAll(where: present.contains)
    }

    /// A folder's files are about to fill the tray. Another folder replaces the one the project was loading, so that
    /// one's files are no longer on their way. Call it once the folder has been read: until then the project still has
    /// them. Missing files stay until they are removed or relinked.
    public mutating func folderOpened(_ url: URL) {
        let path = LibraryPathKey.normalizedFolderPath(url.path)
        guard path != folder else { return }
        folder = path
        loading = []
    }

    /// The person removed or relinked this file.
    public mutating func forget(_ url: URL) {
        let key = LibraryPathKey.normalizedFilePath(url.path)
        missing.removeAll { $0 == key }
        loading.remove(key)
    }

    private mutating func addMissing(_ path: String) {
        if !missing.contains(path) { missing.append(path) }
    }

    /// The media list to save: what is in the tray, in tray order, plus every listed file that `isKept`. Files
    /// already listed keep their entry. A kept file stays after the one it followed.
    public static func list(
        existing: [ProjectMediaRef],
        present: [URL],
        isKept: (String) -> Bool,
        makeRef: (URL) -> ProjectMediaRef
    ) -> [ProjectMediaRef] {
        var seen: Set<String> = []
        let shown = present.compactMap { url -> (key: String, url: URL)? in
            let standardized = url.standardizedFileURL
            let key = LibraryPathKey.normalizedFilePath(standardized.path)
            return seen.insert(key).inserted ? (key, standardized) : nil
        }
        var listed: [String: ProjectMediaRef] = [:]
        var leading: [ProjectMediaRef] = []
        var following: [String: [ProjectMediaRef]] = [:]
        var anchor: String?
        let shownKeys = seen
        for ref in existing {
            let key = LibraryPathKey.normalizedFilePath(ref.absolutePath)
            if shownKeys.contains(key) {
                if listed[key] == nil { listed[key] = ref }
                anchor = key
            } else if isKept(key), seen.insert(key).inserted {
                if let anchor { following[anchor, default: []].append(ref) } else { leading.append(ref) }
            }
        }
        return leading + shown.flatMap { item -> [ProjectMediaRef] in
            [listed[item.key] ?? makeRef(item.url)] + (following[item.key] ?? [])
        }
    }
}
