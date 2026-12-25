import Foundation
import LuttyFoundation

/// What reading a folder does to the files already in the Media Tray.
public enum LinkedFolderMedia {
    /// Whether scanning `folder` can find `file`.
    public static func isInReach(_ file: URL, of folder: URL, recursive: Bool) -> Bool {
        let folderPath = LibraryPathKey.normalizedFolderPath(folder.path)
        return recursive
            ? LibraryPathKey.isDescendant(filePath: file.path, ofFolderPath: folderPath)
            : LibraryPathKey.parentDirectoryPath(forFilePath: file.path) == folderPath
    }

    /// The files in `tray` to keep when a different folder is opened. It takes the place of the previous folder's own
    /// files, and never of a file the person added themselves, wherever that file is.
    ///
    /// - Parameters:
    ///   - addedIndividually: files known to have been added by the person.
    ///   - foundBefore: what the last scan of the previous folder found.
    ///   - previous: the folder being replaced. Without one, every file was added some other way.
    ///   - examples: Lutty's own samples, which make way for the person's files.
    public static func filesToKeep(
        in tray: [URL],
        addedIndividually: Set<URL>,
        foundBefore: Set<URL>,
        previous: URL?,
        recursive: Bool,
        examples: Set<URL> = []
    ) -> [URL] {
        var seen = examples
        return tray.filter { file in
            guard seen.insert(file).inserted else { return false }
            if addedIndividually.contains(file) { return true }
            guard !foundBefore.contains(file) else { return false }
            return previous.map { !isInReach(file, of: $0, recursive: recursive) } ?? true
        }
    }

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
        var seen = foundBefore
        return tray.filter { file in
            guard seen.insert(file).inserted else { return false }
            return !isInReach(file, of: folder, recursive: recursive) || exists(file)
        }
    }
}

/// A file the person removed from a project. Removing only takes it out of the project: the file on disk and its saved
/// edits are left alone, so adding it again brings the edits back.
public struct RemovedProjectMedia: Codable, Equatable, Sendable {
    /// Its normalised path.
    public var path: String
    /// As on `ProjectMediaRef`, for when it is put back.
    public var addedIndividually: Bool?

    public init(path: String, addedIndividually: Bool? = nil) {
        self.path = LibraryPathKey.normalizedFilePath(path)
        self.addedIndividually = addedIndividually == true ? true : nil
    }

    func following(_ remap: ProjectPathRemap) -> Self {
        Self(path: remap.newPath(for: path) ?? path, addedIndividually: addedIndividually)
    }

    /// `removed`, each file once, without the files that are in the project.
    public static func list(_ removed: [Self], without present: [String]) -> [Self] {
        var seen = Set(present.map(LibraryPathKey.normalizedFilePath))
        return removed.filter { !$0.path.isEmpty && seen.insert($0.path).inserted }
    }

    /// Why `files` can't be removed yet, or nil. A file the Reel or Composite plays has to be taken out there first, so
    /// that removing a file never changes the finished piece.
    public static func problem(removing files: [URL], reel: [URL] = [], composite: [URL] = [],
                               collections: [URL] = [], clipSequences: [URL] = []) -> String? {
        let names = Dictionary(files.map { (LibraryPathKey.normalizedFilePath($0.path), $0.lastPathComponent) },
                               uniquingKeysWith: { first, _ in first })
        for (place, used) in [("the Reel", reel), ("the Composite", composite),
                              ("a collection", collections), ("a clip sequence", clipSequences)] {
            let inUse = Set(used.map { LibraryPathKey.normalizedFilePath($0.path) }).intersection(names.keys)
            guard let first = inUse.min(), let name = names[first] else { continue }
            return inUse.count == 1
                ? "\(name) is in \(place). Take it out there first."
                : "\(inUse.count) of these files are in \(place). Take them out there first."
        }
        return nil
    }
}

/// Files a project lists that aren't in the Media Tray: the ones that couldn't be found when it was opened, and the
/// ones still being added. A save that only looked at the tray would drop them from the project, with the bookmark
/// and fingerprint needed to find them again.
public struct UnresolvedProjectMedia: Equatable, Sendable {
    private var missing: [String] = []
    private var loading: Set<String> = []
    private var folder: String?

    /// The linked folder the project was opened with, or the one that replaced it.
    public var folderURL: URL? { folder.map { URL(fileURLWithPath: $0, isDirectory: true) } }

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

    /// A file the project lists that isn't on disk, such as one whose relinking was undone.
    public mutating func markMissing(_ url: URL) { addMissing(LibraryPathKey.normalizedFilePath(url.path)) }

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
            let key = LibraryPathKey.normalizedFilePath(url.path)
            return seen.insert(key).inserted ? (key, url) : nil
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
            [listed[item.key] ?? makeRef(item.url.standardizedFileURL)] + (following[item.key] ?? [])
        }
    }
}
