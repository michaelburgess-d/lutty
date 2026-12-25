import Darwin
import Foundation
import LuttyFoundation
import os

/// A named page style persisted in `CollectionPageStyles.json`.
public struct SavedCollectionPageStyle: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let maxNameLength = 80

    public var name: String
    public var style: CollectionPageStyle

    public var id: String { name }

    public init(name: String, style: CollectionPageStyle) {
        self.name = name
        self.style = style
    }

    public static func validateName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("Give the page style a name.")
        }
        guard trimmed.count <= maxNameLength else {
            throw LuttyError.message("Page style name must be \(maxNameLength) characters or fewer.")
        }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) else {
            throw LuttyError.message("Page style name must be a single line.")
        }
        return trimmed
    }
}

/// Thrown when saving a page style under a name that is already used and replacement was not requested.
public struct CollectionPageStyleExistsError: LocalizedError, Equatable, Sendable {
    public let existingName: String

    public init(existingName: String) {
        self.existingName = existingName
    }

    public var errorDescription: String? {
        "A page style named “\(existingName)” already exists."
    }
}

/// Persistent store for named `CollectionPageStyle` entries at `CollectionPageStyles.json`.
///
/// Mirrors `UserExportPresetStore`: short in-memory reads use `OSAllocatedUnfairLock`, while disk
/// reads and atomic writes are serialised by `writeLock` and a cross-process `POSIXFileLock`.
/// An unreadable file is reported and never overwritten.
public final class CollectionPageStyleStore: Sendable {
    public static let currentVersion = 1
    public static let maximumFileBytes = 1024 * 1024

    private struct DiskDocument: Codable {
        var version: Int
        var styles: [SavedCollectionPageStyle]

        init(version: Int = CollectionPageStyleStore.currentVersion, styles: [SavedCollectionPageStyle] = []) {
            self.version = version
            self.styles = styles
        }

        private enum CodingKeys: String, CodingKey {
            case version, styles
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            guard (1...CollectionPageStyleStore.currentVersion).contains(version) else {
                styles = []
                return
            }
            styles = try container.decodeIfPresent([SavedCollectionPageStyle].self, forKey: .styles) ?? []
        }
    }

    private struct State {
        var styles: [SavedCollectionPageStyle] = []
        var loadError: String? = nil
        var fileIdentity: FileStatIdentity? = nil
    }

    public let fileURL: URL
    public var directory: URL { fileURL.deletingLastPathComponent() }
    private var lockFileURL: URL { directory.appending(path: ".\(fileURL.lastPathComponent).lock") }
    private let state: OSAllocatedUnfairLock<State>
    private let writeLock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
        let initial = Self.loadInitialState(from: self.fileURL)
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    public convenience init(directory: URL) {
        self.init(fileURL: directory.appending(path: "CollectionPageStyles.json"))
    }

    private static let storeCache = OSAllocatedUnfairLock<[String: CollectionPageStyleStore]>(initialState: [:])
    private static let storeCacheLimit = 64

    /// Process-wide store honouring `LUTTY_PAGE_STYLES_PATH` or `LUTTY_PAGE_STYLES_DIR` when set,
    /// re-stat'ing `(mtime, inode, size)` to detect cross-process edits.
    public static var shared: CollectionPageStyleStore {
        let env = ProcessInfo.processInfo.environment
        let overrideURL: URL?
        if let path = env["LUTTY_PAGE_STYLES_PATH"], !path.isEmpty {
            overrideURL = URL(fileURLWithPath: path).standardizedFileURL
        } else if let dir = env["LUTTY_PAGE_STYLES_DIR"], !dir.isEmpty {
            overrideURL = URL(fileURLWithPath: dir, isDirectory: true)
                .appending(path: "CollectionPageStyles.json")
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
            let created = CollectionPageStyleStore(fileURL: url)
            let store = storeCache.withLock { cache -> CollectionPageStyleStore in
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

    private static let sharedDefault = CollectionPageStyleStore(
        fileURL: URL.applicationSupportDirectory.appending(path: "Lutty/CollectionPageStyles.json")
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

    /// Loads and returns all saved styles sorted by name, throwing if the file cannot be read.
    public func load() throws -> [SavedCollectionPageStyle] {
        try checkReadable()
        return state.withLock(\.styles)
    }

    /// Returns cached styles (empty when unreadable), refreshing first if the file changed on disk.
    public func allStyles() -> [SavedCollectionPageStyle] {
        refreshIfChangedOnDisk()
        return state.withLock(\.styles)
    }

    /// Case-insensitive trimmed lookup by name.
    public func style(named name: String) -> SavedCollectionPageStyle? {
        refreshIfChangedOnDisk()
        let key = Self.normalizedName(name)
        guard !key.isEmpty else { return nil }
        return state.withLock { $0.styles.first { Self.normalizedName($0.name) == key } }
    }

    public func contains(named name: String) -> Bool {
        style(named: name) != nil
    }

    /// Reloads state from disk under the file lock.
    public func reload() throws {
        try writeLock.withLock {
            do {
                let loaded = try readDiskStateWithOptionalLock()
                state.withLock { $0 = loaded }
            } catch {
                let message = (error as? LuttyError)?.errorDescription
                    ?? "The saved page styles file at \(fileURL.path) can’t be read."
                let identity = FileStatIdentity.stat(at: fileURL)
                state.withLock { $0 = State(loadError: message, fileIdentity: identity) }
                throw LuttyError.message(message)
            }
        }
    }

    /// Saves a named page style. Refuses to overwrite an existing style of the same name unless `replace` is true.
    @discardableResult
    public func save(
        _ style: CollectionPageStyle,
        named name: String,
        replace: Bool = false
    ) throws -> SavedCollectionPageStyle {
        let validName = try SavedCollectionPageStyle.validateName(name)
        let validStyle = try style.validated()
        let key = Self.normalizedName(validName)
        return try withLockedTransaction { snapshot in
            var next = snapshot.styles
            let entry = SavedCollectionPageStyle(name: validName, style: validStyle)
            if let existingIndex = next.firstIndex(where: { Self.normalizedName($0.name) == key }) {
                guard replace else {
                    throw CollectionPageStyleExistsError(existingName: next[existingIndex].name)
                }
                next[existingIndex] = entry
            } else {
                next.append(entry)
            }
            let sorted = Self.sortStyles(next)
            try writeDocument(styles: sorted)
            var updated = snapshot
            updated.styles = sorted
            return (entry, updated)
        }
    }

    /// Renames an existing saved page style.
    @discardableResult
    public func rename(_ oldName: String, to newName: String) throws -> SavedCollectionPageStyle {
        let oldTrimmed = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldKey = Self.normalizedName(oldTrimmed)
        guard !oldKey.isEmpty else {
            throw LuttyError.message("There is no page style named “\(oldTrimmed)”.")
        }
        let validNew = try SavedCollectionPageStyle.validateName(newName)
        let newKey = Self.normalizedName(validNew)
        return try withLockedTransaction { snapshot in
            var next = snapshot.styles
            guard let index = next.firstIndex(where: { Self.normalizedName($0.name) == oldKey }) else {
                throw LuttyError.message("There is no page style named “\(oldTrimmed)”.")
            }
            if let conflict = next.firstIndex(where: { $0.name != next[index].name && Self.normalizedName($0.name) == newKey }) {
                throw LuttyError.message("A page style named “\(next[conflict].name)” already exists.")
            }
            var updatedEntry = next[index]
            updatedEntry.name = validNew
            next[index] = updatedEntry
            let sorted = Self.sortStyles(next)
            try writeDocument(styles: sorted)
            var updated = snapshot
            updated.styles = sorted
            return (updatedEntry, updated)
        }
    }

    /// Removes an existing saved page style by case-insensitive trimmed name.
    @discardableResult
    public func remove(named name: String) throws -> SavedCollectionPageStyle {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedName(trimmed)
        return try withLockedTransaction { snapshot in
            guard !key.isEmpty,
                  let index = snapshot.styles.firstIndex(where: { Self.normalizedName($0.name) == key }) else {
                throw LuttyError.message("There is no page style named “\(trimmed)”.")
            }
            var next = snapshot.styles
            let removed = next.remove(at: index)
            try writeDocument(styles: next)
            var updated = snapshot
            updated.styles = next
            return (removed, updated)
        }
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
                throw LuttyError.message("Could not lock the saved page styles folder at \(directory.path). Try again.")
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
                ?? "The saved page styles file at \(fileURL.path) can’t be read."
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

    private func writeDocument(styles: [SavedCollectionPageStyle]) throws {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: fileURL, expectDirectory: false)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(DiskDocument(version: Self.currentVersion, styles: styles))
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The saved page styles file exceeds the 1 MiB limit.")
        }
        try Self.writePrivateAtomicFile(data, to: fileURL, in: directory)
    }

    private static func validateNotSymlink(at url: URL, expectDirectory: Bool) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let code = errno
            if code == ENOENT { return }
            let reason = String(cString: strerror(code))
            throw LuttyError.message("Could not inspect saved page styles path \(url.path): \(reason).")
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

    private static func writePrivateAtomicFile(_ data: Data, to destination: URL, in directory: URL) throws {
        let tempURL = directory.appending(path: ".CollectionPageStyles-\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not create temporary page styles file: \(reason).")
        }
        var closed = false
        var published = false
        defer {
            if !closed { _ = close(fd) }
            if !published { _ = unlink(tempURL.path) }
        }
        if fchmod(fd, 0o600) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not set permissions on page styles file: \(reason).")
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
                    throw LuttyError.message("Could not write page styles file: \(reason).")
                }
                written += count
            }
        }
        if fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                let reason = String(cString: strerror(code))
                throw LuttyError.message("Could not flush page styles file: \(reason).")
            }
        }
        if close(fd) != 0 {
            closed = true
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not close page styles file: \(reason).")
        }
        closed = true
        try validateNotSymlink(at: destination, expectDirectory: false)
        if Darwin.rename(tempURL.path, destination.path) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not publish page styles file: \(reason).")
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
                loadError: "The saved page styles file at \(url.path) can’t be read.",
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
                limitMessage: "The saved page styles file exceeds the 1 MiB limit."
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return State(fileIdentity: nil)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return State(fileIdentity: nil)
        } catch let error as BoundedInput.Invalid {
            throw LuttyError.message(error.message)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
            let reason = String(cString: strerror(Int32(error.code)))
            throw LuttyError.message("Could not read saved page styles file at \(url.path): \(reason).")
        }
        let document: DiskDocument
        do {
            document = try JSONDecoder().decode(DiskDocument.self, from: data)
        } catch let error as LuttyError {
            throw LuttyError.message("Invalid saved page styles file at \(url.path): \(error.errorDescription ?? "invalid entry")")
        } catch {
            throw LuttyError.message("The saved page styles file at \(url.path) isn’t valid JSON and won’t be overwritten.")
        }
        if document.version > currentVersion {
            throw LuttyError.message("The saved page styles file (version \(document.version)) requires a newer version of Lutty.")
        }
        guard document.version >= 1 else {
            throw LuttyError.message("Unsupported saved page styles file version \(document.version).")
        }
        var loaded: [SavedCollectionPageStyle] = []
        var seenNames: Set<String> = []
        for entry in document.styles {
            let validName = try SavedCollectionPageStyle.validateName(entry.name)
            let validStyle = try entry.style.validated()
            let key = normalizedName(validName)
            guard seenNames.insert(key).inserted else {
                throw LuttyError.message("Duplicate page style “\(validName)” in \(url.path).")
            }
            loaded.append(SavedCollectionPageStyle(name: validName, style: validStyle))
        }
        return State(
            styles: sortStyles(loaded),
            loadError: nil,
            fileIdentity: identity
        )
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func sortStyles(_ styles: [SavedCollectionPageStyle]) -> [SavedCollectionPageStyle] {
        styles.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.name < rhs.name : order == .orderedAscending
        }
    }
}
