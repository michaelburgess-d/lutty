import CryptoKit
import Darwin
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import os

/// A named Composite lesson theme persisted in `LessonThemes.json`.
public struct SavedCompositeLessonTheme: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let maxNameLength = 80

    public var name: String
    public var theme: CompositeLessonTheme

    public var id: String { name }

    public init(name: String, theme: CompositeLessonTheme) {
        self.name = name
        self.theme = theme
    }

    public static func validateName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("Give the theme a name.")
        }
        guard trimmed.count <= maxNameLength else {
            throw LuttyError.message("Theme name must be \(maxNameLength) characters or fewer.")
        }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) else {
            throw LuttyError.message("Theme name must be a single line.")
        }
        return trimmed
    }
}

/// Thrown when saving a lesson theme under a name that is already used and replacement was not requested.
public struct CompositeLessonThemeExistsError: LocalizedError, Equatable, Sendable {
    public let existingName: String

    public init(existingName: String) {
        self.existingName = existingName
    }

    public var errorDescription: String? {
        "A theme named “\(existingName)” already exists."
    }
}

/// Persistent store for named `CompositeLessonTheme` entries at `LessonThemes.json` with immutable copied
/// image and font assets in a sibling `LessonThemeAssets/` folder.
///
/// Mirrors `CollectionPageStyleStore`: short in-memory reads use `OSAllocatedUnfairLock`, while disk
/// reads and atomic writes are serialised by `writeLock` and a cross-process `POSIXFileLock`.
/// An unreadable file is reported and never overwritten.
public final class CompositeLessonThemeStore: Sendable {
    public static let currentVersion = 1
    public static let maximumFileBytes = 4 * 1024 * 1024
    public static let maximumAssetBytes = 32 * 1024 * 1024

    private struct DiskDocument: Codable {
        var version: Int
        var themes: [SavedCompositeLessonTheme]

        init(version: Int = CompositeLessonThemeStore.currentVersion, themes: [SavedCompositeLessonTheme] = []) {
            self.version = version
            self.themes = themes
        }

        private enum CodingKeys: String, CodingKey {
            case version, themes
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            guard (1...CompositeLessonThemeStore.currentVersion).contains(version) else {
                themes = []
                return
            }
            themes = try container.decodeIfPresent([SavedCompositeLessonTheme].self, forKey: .themes) ?? []
        }
    }

    private struct State {
        var themes: [SavedCompositeLessonTheme] = []
        var loadError: String? = nil
        var fileIdentity: FileStatIdentity? = nil
    }

    public let fileURL: URL
    public var directory: URL { fileURL.deletingLastPathComponent() }
    public var assetsDirectory: URL {
        directory.appending(path: CompositeLessonTheme.assetsDirectoryName, directoryHint: .isDirectory)
    }
    private var lockFileURL: URL { directory.appending(path: ".\(fileURL.lastPathComponent).lock") }
    private let state: OSAllocatedUnfairLock<State>
    private let writeLock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
        let initial = Self.loadInitialState(from: self.fileURL)
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    public convenience init(directory: URL) {
        self.init(fileURL: directory.appending(path: "LessonThemes.json"))
    }

    private static let storeCache = OSAllocatedUnfairLock<[String: CompositeLessonThemeStore]>(initialState: [:])
    private static let storeCacheLimit = 64

    /// Process-wide store honouring `LUTTY_LESSON_THEMES_PATH` or `LUTTY_LESSON_THEMES_DIR` when set,
    /// re-stat'ing `(mtime, inode, size)` to detect cross-process edits.
    public static var shared: CompositeLessonThemeStore {
        let env = ProcessInfo.processInfo.environment
        let overrideURL: URL?
        if let path = env["LUTTY_LESSON_THEMES_PATH"], !path.isEmpty {
            overrideURL = URL(fileURLWithPath: path).standardizedFileURL
        } else if let dir = env["LUTTY_LESSON_THEMES_DIR"], !dir.isEmpty {
            overrideURL = URL(fileURLWithPath: dir, isDirectory: true)
                .appending(path: "LessonThemes.json")
                .standardizedFileURL
        } else {
            overrideURL = nil
        }
        if let url = overrideURL {
            let cacheKey = url.path
            if let cached = storeCache.withLock({ $0[cacheKey] }) {
                cached.refreshIfChangedOnDisk()
                return cached
            }
            let created = CompositeLessonThemeStore(fileURL: url)
            let store = storeCache.withLock { cache -> CompositeLessonThemeStore in
                if let existing = cache[cacheKey] {
                    return existing
                }
                if cache.count >= storeCacheLimit {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[cacheKey] = created
                return created
            }
            if store !== created {
                store.refreshIfChangedOnDisk()
            }
            return store
        }
        sharedDefault.refreshIfChangedOnDisk()
        return sharedDefault
    }

    private static let sharedDefault = CompositeLessonThemeStore(
        fileURL: URL.applicationSupportDirectory.appending(path: "Lutty/LessonThemes.json")
    )

    /// Non-nil when the on-disk file could not be read safely. Writes are refused until resolved.
    public var loadError: String? {
        refreshIfChangedOnDisk()
        return state.withLock(\.loadError)
    }

    /// Throws `LuttyError.message` if the store failed to load an existing file.
    public func checkReadable() throws {
        refreshIfChangedOnDisk()
        if let error = state.withLock(\.loadError) {
            throw LuttyError.message(error)
        }
    }

    /// Loads and returns all saved themes sorted by name, throwing if the file cannot be read.
    public func load() throws -> [SavedCompositeLessonTheme] {
        try checkReadable()
        return state.withLock(\.themes)
    }

    /// Returns cached themes (empty when unreadable), refreshing first if the file changed on disk.
    public func allThemes() -> [SavedCompositeLessonTheme] {
        refreshIfChangedOnDisk()
        return state.withLock(\.themes)
    }

    /// Case-insensitive trimmed lookup by name.
    public func theme(named name: String) -> SavedCompositeLessonTheme? {
        refreshIfChangedOnDisk()
        let key = Self.normalizedName(name)
        guard !key.isEmpty else { return nil }
        return state.withLock { $0.themes.first { Self.normalizedName($0.name) == key } }
    }

    public func contains(named name: String) -> Bool {
        theme(named: name) != nil
    }

    /// Reloads state from disk under the file lock.
    public func reload() throws {
        try writeLock.withLock {
            do {
                let loaded = try readDiskStateWithOptionalLock()
                state.withLock { $0 = loaded }
            } catch {
                let message = (error as? LuttyError)?.errorDescription
                    ?? "The saved themes file at \(fileURL.path) can’t be read."
                let identity = FileStatIdentity.stat(at: fileURL)
                state.withLock { $0 = State(loadError: message, fileIdentity: identity) }
                throw LuttyError.message(message)
            }
        }
    }

    /// Captures the appearance of `project` (copying referenced images and custom fonts into the store)
    /// and saves it under `name`.
    @discardableResult
    public func save(
        from project: CompositeProject,
        baseDirectory: URL? = nil,
        named name: String,
        replace: Bool = false
    ) throws -> SavedCompositeLessonTheme {
        let validName = try SavedCompositeLessonTheme.validateName(name)
        let key = Self.normalizedName(validName)
        return try withLockedTransaction { snapshot in
            var next = snapshot.themes
            let existingIndex = next.firstIndex(where: { Self.normalizedName($0.name) == key })
            if let existingIndex, !replace {
                throw CompositeLessonThemeExistsError(existingName: next[existingIndex].name)
            }

            let captured = try CompositeLessonTheme.capturing(from: project) { rawPath, kind in
                try self.importAssetLocked(rawPath: rawPath, kind: kind, baseDirectory: baseDirectory)
            }
            let validTheme = try captured.validated(requireStoreRelativeAssets: true)
            let entry = SavedCompositeLessonTheme(name: validName, theme: validTheme)
            if let existingIndex {
                next[existingIndex] = entry
            } else {
                next.append(entry)
            }
            let sorted = Self.sortThemes(next)
            try writeDocument(themes: sorted)
            var updated = snapshot
            updated.themes = sorted
            return (entry, updated)
        }
    }

    /// Saves an already-prepared `CompositeLessonTheme` whose assets already live in this store.
    @discardableResult
    public func save(
        _ theme: CompositeLessonTheme,
        named name: String,
        replace: Bool = false
    ) throws -> SavedCompositeLessonTheme {
        let validName = try SavedCompositeLessonTheme.validateName(name)
        let validTheme = try theme.validated(requireStoreRelativeAssets: true)
        let key = Self.normalizedName(validName)
        return try withLockedTransaction { snapshot in
            var next = snapshot.themes
            let entry = SavedCompositeLessonTheme(name: validName, theme: validTheme)
            if let existingIndex = next.firstIndex(where: { Self.normalizedName($0.name) == key }) {
                guard replace else {
                    throw CompositeLessonThemeExistsError(existingName: next[existingIndex].name)
                }
                next[existingIndex] = entry
            } else {
                next.append(entry)
            }
            let sorted = Self.sortThemes(next)
            try writeDocument(themes: sorted)
            var updated = snapshot
            updated.themes = sorted
            return (entry, updated)
        }
    }

    /// Renames an existing saved lesson theme.
    @discardableResult
    public func rename(_ oldName: String, to newName: String) throws -> SavedCompositeLessonTheme {
        let oldTrimmed = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldKey = Self.normalizedName(oldTrimmed)
        guard !oldKey.isEmpty else {
            throw LuttyError.message("There is no theme named “\(oldTrimmed)”.")
        }
        let validNew = try SavedCompositeLessonTheme.validateName(newName)
        let newKey = Self.normalizedName(validNew)
        return try withLockedTransaction { snapshot in
            var next = snapshot.themes
            guard let index = next.firstIndex(where: { Self.normalizedName($0.name) == oldKey }) else {
                throw LuttyError.message("There is no theme named “\(oldTrimmed)”.")
            }
            if let conflict = next.firstIndex(where: { $0.name != next[index].name && Self.normalizedName($0.name) == newKey }) {
                throw LuttyError.message("A theme named “\(next[conflict].name)” already exists.")
            }
            var updatedEntry = next[index]
            updatedEntry.name = validNew
            next[index] = updatedEntry
            let sorted = Self.sortThemes(next)
            try writeDocument(themes: sorted)
            var updated = snapshot
            updated.themes = sorted
            return (updatedEntry, updated)
        }
    }

    /// Removes an existing saved lesson theme by case-insensitive trimmed name.
    /// Copied assets remain on disk so lessons that already applied the theme keep rendering.
    @discardableResult
    public func remove(named name: String) throws -> SavedCompositeLessonTheme {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedName(trimmed)
        return try withLockedTransaction { snapshot in
            guard !key.isEmpty,
                  let index = snapshot.themes.firstIndex(where: { Self.normalizedName($0.name) == key }) else {
                throw LuttyError.message("There is no theme named “\(trimmed)”.")
            }
            var next = snapshot.themes
            let removed = next.remove(at: index)
            try writeDocument(themes: next)
            var updated = snapshot
            updated.themes = next
            return (removed, updated)
        }
    }

    /// Resolves a store-relative asset path (such as `"LessonThemeAssets/image-a1b2c3d4.png"`) to its
    /// verified file URL inside `assetsDirectory`.
    public func assetURL(for relativeAssetPath: String) throws -> URL {
        let trimmed = relativeAssetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "\(CompositeLessonTheme.assetsDirectoryName)/"
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              trimmed.hasPrefix(prefix),
              !trimmed.split(separator: "/").contains("..") else {
            throw LuttyError.message("The theme asset path isn’t valid.")
        }
        let fileName = String(trimmed.dropFirst(prefix.count))
        guard !fileName.isEmpty, !fileName.contains("/") else {
            throw LuttyError.message("The theme asset path isn’t valid.")
        }
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: assetsDirectory, expectDirectory: true)
        let target = assetsDirectory.appending(path: fileName).standardizedFileURL
        try Self.validateNotSymlink(at: target, expectDirectory: false)
        return target
    }

    /// Returns distinct fonts referenced by `saved` that are not installed on this Mac (registering any
    /// bundled font files stored alongside `LessonThemes.json` first).
    public func missingFonts(for saved: SavedCompositeLessonTheme) -> [String] {
        saved.theme.missingFonts { rawPath in
            try? self.assetURL(for: rawPath)
        }
    }

    /// Applies `saved` to `project`, resolving every copied image/font asset to its immutable store path.
    public func apply(
        _ saved: SavedCompositeLessonTheme,
        to project: CompositeProject,
        fontReplacements: [String: String] = [:],
        overrideAllFontsWith: String? = nil
    ) throws -> CompositeLessonTheme.ApplyResult {
        try saved.theme.applying(
            to: project,
            fontReplacements: fontReplacements,
            overrideAllFontsWith: overrideAllFontsWith
        ) { rawPath in
            let url = try self.assetURL(for: rawPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LuttyError.message("A saved image or font for theme “\(saved.name)” is missing from the themes folder.")
            }
            return url.path
        }
    }

    // MARK: - Asset Import

    private func importAssetLocked(
        rawPath: String,
        kind: CompositeLessonTheme.AssetKind,
        baseDirectory: URL?
    ) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("A theme image path is empty.")
        }

        // Resolve the source file the same way Composite resolves it when rendering.
        let sourceURL: URL
        if trimmed.hasPrefix("\(CompositeLessonTheme.assetsDirectoryName)/"),
           let existingInStore = try? assetURL(for: trimmed),
           FileManager.default.fileExists(atPath: existingInStore.path) {
            sourceURL = existingInStore
        } else if kind == .titleCardImage || kind == .backgroundImage {
            let direct = CompositeSource.resolveFilePath(trimmed, relativeTo: baseDirectory)
            if FileManager.default.fileExists(atPath: direct.path) {
                sourceURL = direct
            } else {
                sourceURL = RecordLayoutAssetStore.resolveAssetURL(trimmed, relativeTo: baseDirectory)
            }
        } else {
            sourceURL = RecordLayoutAssetStore.resolveAssetURL(trimmed, relativeTo: baseDirectory)
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw LuttyError.message("Can’t save the theme because “\(sourceURL.lastPathComponent)” is missing.")
        }

        let sourceData: Data
        do {
            sourceData = try BoundedInput.readRegularFile(
                sourceURL,
                limit: Self.maximumAssetBytes,
                limitMessage: "The file “\(sourceURL.lastPathComponent)” is larger than the 32 MiB theme limit."
            )
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(error.message)
        } catch {
            throw LuttyError.message("Couldn’t read “\(sourceURL.lastPathComponent)” for the theme.")
        }
        guard !sourceData.isEmpty else {
            throw LuttyError.message("The file “\(sourceURL.lastPathComponent)” is empty.")
        }

        let ext = sourceURL.pathExtension.lowercased()
        let payloadData: Data
        let finalExt: String

        if kind == .font {
            payloadData = sourceData
            finalExt = ext.isEmpty ? "ttf" : Self.sanitizedExtension(ext, fallback: "ttf")
        } else if ext == "svg" || ext == "pdf" {
            guard let rasterized = RecordLayoutAssetStore.rasterizeVectorAsset(at: sourceURL),
                  let pngData = RecordLayoutAssetStore.encodePNGData(for: rasterized) else {
                throw LuttyError.message("Couldn’t convert “\(sourceURL.lastPathComponent)” for the theme.")
            }
            payloadData = pngData
            finalExt = "png"
        } else {
            let imageSource = CGImageSourceCreateWithData(sourceData as CFData, nil)
            guard imageSource.map({ CGImageSourceGetCount($0) > 0 }) ?? false else {
                throw LuttyError.message("“\(sourceURL.lastPathComponent)” isn’t a supported image.")
            }
            payloadData = sourceData
            finalExt = Self.sanitizedExtension(ext, fallback: "png")
        }

        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try Self.validateNotSymlink(at: assetsDirectory, expectDirectory: true)
        try FileManager.default.createDirectory(
            at: assetsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        // Content-addressed filename with no original path or lesson filename stem.
        let hash = Self.contentHash(payloadData)
        let fileName = "\(kind.rawValue)-\(hash).\(finalExt)"
        let destination = assetsDirectory.appending(path: fileName).standardizedFileURL
        try Self.validateNotSymlink(at: destination, expectDirectory: false)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try Self.writePrivateAtomicFile(payloadData, to: destination, in: assetsDirectory, tempPrefix: ".LessonThemeAsset")
        }
        return "\(CompositeLessonTheme.assetsDirectoryName)/\(fileName)"
    }

    private static func contentHash(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func sanitizedExtension(_ raw: String, fallback: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) }).lowercased()
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(8))
    }

    // MARK: - Disk I/O

    private func refreshIfChangedOnDisk() {
        let cachedIdentity = state.withLock(\.fileIdentity)
        let diskIdentity = FileStatIdentity.stat(at: fileURL)
        guard diskIdentity != cachedIdentity else { return }
        try? reload()
    }

    private func withLockedTransaction<T>(_ body: (State) throws -> (T, State?)) throws -> T {
        try writeLock.withLock {
            let preSnapshot = state.withLock { $0 }
            if let loadError = preSnapshot.loadError,
               FileStatIdentity.stat(at: fileURL) == preSnapshot.fileIdentity {
                throw LuttyError.message(loadError)
            }
            try Self.validateNotSymlink(at: directory, expectDirectory: true)
            try Self.validateNotSymlink(at: fileURL, expectDirectory: false)
            let lockResult: Result<T, Error>
            do {
                lockResult = try POSIXFileLock.withExclusiveLock(at: lockFileURL, timeout: .seconds(5)) {
                    Result {
                        let current = try refreshStateLocked()
                        if let loadError = current.loadError {
                            throw LuttyError.message(loadError)
                        }
                        let (result, nextState) = try body(current)
                        if var committed = nextState {
                            committed.fileIdentity = FileStatIdentity.stat(at: fileURL)
                            let finalState = committed
                            state.withLock { $0 = finalState }
                        }
                        return result
                    }
                }
            } catch is POSIXError {
                throw LuttyError.message("Could not lock the saved themes folder at \(directory.path). Try again.")
            }
            return try lockResult.get()
        }
    }

    private func refreshStateLocked() throws -> State {
        let cached = state.withLock { $0 }
        let diskIdentity = FileStatIdentity.stat(at: fileURL)
        if diskIdentity == cached.fileIdentity {
            return cached
        }
        do {
            let reloaded = try Self.readDiskState(from: fileURL)
            state.withLock { $0 = reloaded }
            return reloaded
        } catch {
            let message = (error as? LuttyError)?.errorDescription
                ?? "The saved themes file at \(fileURL.path) can’t be read."
            state.withLock { $0 = State(loadError: message, fileIdentity: diskIdentity) }
            throw LuttyError.message(message)
        }
    }

    private func readDiskStateWithOptionalLock() throws -> State {
        guard let dirStat = FileStatIdentity.stat(at: directory),
              (dirStat.mode & S_IFMT) == S_IFDIR,
              FileStatIdentity.stat(at: fileURL) != nil || FileStatIdentity.stat(at: lockFileURL) != nil else {
            return try Self.readDiskState(from: fileURL)
        }
        let readResult: Result<State, Error>
        do {
            readResult = try POSIXFileLock.withExclusiveLock(
                at: lockFileURL,
                createParentDirectory: false,
                timeout: .seconds(5)
            ) {
                Result { try Self.readDiskState(from: fileURL) }
            }
        } catch is POSIXError {
            return try Self.readDiskState(from: fileURL)
        }
        return try readResult.get()
    }

    private func writeDocument(themes: [SavedCompositeLessonTheme]) throws {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: fileURL, expectDirectory: false)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(DiskDocument(version: Self.currentVersion, themes: themes))
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The saved themes file exceeds the 4 MiB limit.")
        }
        try Self.writePrivateAtomicFile(data, to: fileURL, in: directory, tempPrefix: ".LessonThemes")
    }

    private static func validateNotSymlink(at url: URL, expectDirectory: Bool) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let code = errno
            if code == ENOENT { return }
            let reason = String(cString: strerror(code))
            throw LuttyError.message("Could not inspect saved themes path \(url.path): \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw LuttyError.message("Refusing to access symbolic link at \(url.path).")
        }
        if expectDirectory {
            guard fileType == S_IFDIR else {
                throw LuttyError.message("Expected a folder at \(url.path).")
            }
        } else {
            guard fileType == S_IFREG else {
                throw LuttyError.message("Expected a regular file at \(url.path).")
            }
        }
    }

    private static func writePrivateAtomicFile(
        _ data: Data,
        to destination: URL,
        in directory: URL,
        tempPrefix: String
    ) throws {
        let tempURL = directory.appending(path: "\(tempPrefix)-\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not create temporary themes file: \(reason).")
        }
        var closed = false
        var published = false
        defer {
            if !closed { _ = close(fd) }
            if !published { _ = unlink(tempURL.path) }
        }
        if fchmod(fd, 0o600) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not set permissions on themes file: \(reason).")
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    let reason = String(cString: strerror(code))
                    throw LuttyError.message("Could not write themes file: \(reason).")
                }
                written += count
            }
        }
        if fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                let reason = String(cString: strerror(code))
                throw LuttyError.message("Could not flush themes file: \(reason).")
            }
        }
        if close(fd) != 0 {
            closed = true
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not close themes file: \(reason).")
        }
        closed = true
        try validateNotSymlink(at: destination, expectDirectory: false)
        if Darwin.rename(tempURL.path, destination.path) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not publish themes file: \(reason).")
        }
        published = true
    }

    private static func loadInitialState(from url: URL) -> State {
        let identity = FileStatIdentity.stat(at: url)
        do {
            return try readDiskState(from: url)
        } catch let error as LuttyError {
            return State(loadError: error.errorDescription, fileIdentity: identity)
        } catch {
            return State(
                loadError: "The saved themes file at \(url.path) can’t be read.",
                fileIdentity: identity
            )
        }
    }

    private static func readDiskState(from url: URL) throws -> State {
        try validateNotSymlink(at: url.deletingLastPathComponent(), expectDirectory: true)
        try validateNotSymlink(at: url, expectDirectory: false)
        let identity = FileStatIdentity.stat(at: url)
        let data: Data
        do {
            data = try BoundedInput.readRegularFile(
                url,
                limit: maximumFileBytes,
                limitMessage: "The saved themes file exceeds the 4 MiB limit."
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return State(fileIdentity: nil)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return State(fileIdentity: nil)
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(error.message)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            let reason = String(cString: strerror(Int32(error.code)))
            throw LuttyError.message("Could not read saved themes file at \(url.path): \(reason).")
        }
        let document: DiskDocument
        do {
            document = try JSONDecoder().decode(DiskDocument.self, from: data)
        } catch let error as LuttyError {
            throw LuttyError.message("Invalid saved themes file at \(url.path): \(error.errorDescription ?? "invalid entry")")
        } catch {
            throw LuttyError.message("The saved themes file at \(url.path) isn’t valid JSON and won’t be overwritten.")
        }
        if document.version > currentVersion {
            throw LuttyError.message("The saved themes file (version \(document.version)) requires a newer version of Lutty.")
        }
        guard document.version >= 1 else {
            throw LuttyError.message("Unsupported saved themes file version \(document.version).")
        }
        var loaded: [SavedCompositeLessonTheme] = []
        var seenNames: Set<String> = []
        for entry in document.themes {
            let validName = try SavedCompositeLessonTheme.validateName(entry.name)
            let validTheme = try entry.theme.validated(requireStoreRelativeAssets: true)
            let key = normalizedName(validName)
            guard seenNames.insert(key).inserted else {
                throw LuttyError.message("Duplicate theme “\(validName)” in \(url.path).")
            }
            loaded.append(SavedCompositeLessonTheme(name: validName, theme: validTheme))
        }
        return State(
            themes: sortThemes(loaded),
            loadError: nil,
            fileIdentity: identity
        )
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func sortThemes(_ themes: [SavedCompositeLessonTheme]) -> [SavedCompositeLessonTheme] {
        themes.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.name < rhs.name : order == .orderedAscending
        }
    }
}
