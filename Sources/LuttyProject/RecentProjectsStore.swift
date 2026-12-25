import Darwin
import Foundation
import LuttyFoundation
import OSLog
import LuttyCore
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// One persisted entry in Lutty's app-global recent projects list (`recent-projects.json`).
public struct RecentProjectEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: ProjectKind
    public var packagePath: String
    public var bookmarkData: Data?
    public var lastOpenedAt: Date
    public var modifiedAt: Date
    public var mediaCount: Int
    public var deliverableSummary: String?

    public init(
        id: UUID,
        name: String,
        kind: ProjectKind,
        packagePath: String,
        bookmarkData: Data? = nil,
        lastOpenedAt: Date = Date(),
        modifiedAt: Date = Date(),
        mediaCount: Int = 0,
        deliverableSummary: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.packagePath = packagePath
        self.bookmarkData = bookmarkData
        self.lastOpenedAt = lastOpenedAt
        self.modifiedAt = modifiedAt
        self.mediaCount = mediaCount
        self.deliverableSummary = deliverableSummary
    }
}

/// Live filesystem availability snapshot for one `RecentProjectEntry`, resolved without mounting offline volumes.
public struct ResolvedRecentProject: Equatable, Identifiable, Sendable {
    public var id: UUID { entry.id }
    public var entry: RecentProjectEntry
    public var resolvedURL: URL?
    public var isAvailable: Bool
    public var isUnmountedVolume: Bool
    public var thumbnailURL: URL?

    public init(
        entry: RecentProjectEntry,
        resolvedURL: URL?,
        isAvailable: Bool,
        isUnmountedVolume: Bool,
        thumbnailURL: URL?
    ) {
        self.entry = entry
        self.resolvedURL = resolvedURL
        self.isAvailable = isAvailable
        self.isUnmountedVolume = isUnmountedVolume
        self.thumbnailURL = thumbnailURL
    }
}

/// Hardened app-global persistence store for recent `.luttyproj` packages (`recent-projects.json`).
///
/// Uses `0o700` directory creation, `0o600` temp-file staging with `fsync` + atomic `rename`,
/// `O_NOFOLLOW` symlink rejection, a 1 MiB file-size cap, cross-process `POSIXFileLock`, and
/// corrupt-file recovery that never clobbers unknown newer schema versions.
public actor RecentProjectsStore {
    public static let shared = RecentProjectsStore()
    public static let maxEntries = 24
    public static let currentSchemaVersion = 1
    public static let maximumFileBytes = 1024 * 1024

    public let file: URL

    private var directory: URL { file.deletingLastPathComponent() }
    private var lockFile: URL { directory.appending(path: ".\(file.lastPathComponent).lock") }

    private struct DiskDocument: Codable {
        var schemaVersion: Int
        var entries: [RecentProjectEntry]

        init(schemaVersion: Int = RecentProjectsStore.currentSchemaVersion, entries: [RecentProjectEntry] = []) {
            self.schemaVersion = schemaVersion
            self.entries = entries
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion
            case entries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let version = try container.decode(Int.self, forKey: .schemaVersion)
            schemaVersion = version
            guard (1...RecentProjectsStore.currentSchemaVersion).contains(version) else {
                entries = []
                return
            }
            entries = try container.decodeIfPresent([RecentProjectEntry].self, forKey: .entries) ?? []
        }
    }

    private enum DiskReadOutcome {
        case missing
        case loaded([RecentProjectEntry])
        case unsupportedNewerVersion(Int)
        case invalidFile(String)
        case corrupt(String)
    }

    public static func stateDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let raw = environment["LUTTY_STATE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        }
        return URL.applicationSupportDirectory.appending(path: "Lutty", directoryHint: .isDirectory).standardizedFileURL
    }

    public static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        stateDirectory(environment: environment).appending(path: "recent-projects.json").standardizedFileURL
    }

    public init(
        file: URL = RecentProjectsStore.defaultFileURL()
    ) {
        self.file = file.standardizedFileURL
    }

    /// Loads persisted recent project entries, returning an empty list when the file is missing,
    /// unreadable, corrupt, or written by a newer schema version.
    public func load() -> [RecentProjectEntry] {
        switch readOutcomeWithOptionalLock() {
        case .loaded(let entries):
            return Array(entries.prefix(Self.maxEntries))
        case .missing:
            return []
        case .unsupportedNewerVersion(let version):
            LuttyLog.library.warning(
                "Recent projects file at \(LuttyLog.redactedPath(self.file), privacy: .public) uses newer schema version \(version); ignoring read-only."
            )
            return []
        case .invalidFile(let reason), .corrupt(let reason):
            LuttyLog.library.warning(
                "Could not load recent projects file at \(LuttyLog.redactedPath(self.file), privacy: .public): \(reason, privacy: .public)"
            )
            return []
        }
    }

    /// Records a project open, deduplicating by manifest ID or canonical package path, moving it to
    /// the front, capturing a security-scoped bookmark best-effort, and capping at `maxEntries`.
    @discardableResult
    public func recordOpen(
        manifest: ProjectManifest,
        packageURL: URL,
        deliverableSummary: String? = nil
    ) throws -> [RecentProjectEntry] {
        let canonicalPath = Self.normalizedPackagePath(packageURL.path)
        let bookmark = Self.createBookmark(for: packageURL.standardizedFileURL)
        let now = Date()
        let trimmedName = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmedName.isEmpty ? manifest.kind.displayName : trimmedName
        let summary = deliverableSummary ?? manifest.kind.deliverableSummary

        let newEntry = RecentProjectEntry(
            id: manifest.id,
            name: effectiveName,
            kind: manifest.kind,
            packagePath: canonicalPath,
            bookmarkData: bookmark,
            lastOpenedAt: now,
            modifiedAt: manifest.modifiedAt,
            mediaCount: manifest.mediaItems.count,
            deliverableSummary: summary
        )

        return try performLockedMutation { current in
            var updated = current.filter { entry in
                entry.id != manifest.id && Self.normalizedPackagePath(entry.packagePath) != canonicalPath
            }
            updated.insert(newEntry, at: 0)
            if updated.count > Self.maxEntries {
                updated = Array(updated.prefix(Self.maxEntries))
            }
            return updated
        }
    }

    /// Removes the recent project entry matching `id` and persists the updated list.
    @discardableResult
    public func remove(id: UUID) throws -> [RecentProjectEntry] {
        try performLockedMutation { current in
            current.filter { $0.id != id }
        }
    }

    /// Removes any recent project entry matching `packagePath` (after path normalisation) and persists.
    @discardableResult
    public func remove(packagePath: String) throws -> [RecentProjectEntry] {
        let target = Self.normalizedPackagePath(packagePath)
        return try performLockedMutation { current in
            current.filter { Self.normalizedPackagePath($0.packagePath) != target }
        }
    }

    /// Clears all recent project entries while refusing to clobber files from newer schema versions.
    public func clear() throws {
        _ = try performLockedMutation { _ in [] }
    }

    /// Resolves stored recent entries against the live filesystem without mounting offline volumes or
    /// showing system UI, populating `thumbnailURL` when `thumbnail.jpg` exists inside the package.
    public func resolvedEntries() -> [ResolvedRecentProject] {
        let entries = load()
        return entries.map(Self.resolveEntry)
    }

    // MARK: - Resolution

    private static func resolveEntry(_ entry: RecentProjectEntry) -> ResolvedRecentProject {
        let pathURL = URL(fileURLWithPath: entry.packagePath).standardizedFileURL

        if let bookmark = entry.bookmarkData,
           let bookmarkedURL = resolveBookmark(bookmark) {
            if !VolumeSpace.isUnmountedVolumePath(bookmarkedURL),
               isExistingPackageDirectory(at: bookmarkedURL) {
                return ResolvedRecentProject(
                    entry: entry,
                    resolvedURL: bookmarkedURL,
                    isAvailable: true,
                    isUnmountedVolume: false,
                    thumbnailURL: existingThumbnailURL(in: bookmarkedURL)
                )
            }
        }

        if VolumeSpace.isUnmountedVolumePath(pathURL) {
            return ResolvedRecentProject(
                entry: entry,
                resolvedURL: nil,
                isAvailable: false,
                isUnmountedVolume: true,
                thumbnailURL: nil
            )
        }

        if isExistingPackageDirectory(at: pathURL) {
            return ResolvedRecentProject(
                entry: entry,
                resolvedURL: pathURL,
                isAvailable: true,
                isUnmountedVolume: false,
                thumbnailURL: existingThumbnailURL(in: pathURL)
            )
        }

        return ResolvedRecentProject(
            entry: entry,
            resolvedURL: nil,
            isAvailable: false,
            isUnmountedVolume: false,
            thumbnailURL: nil
        )
    }

    private static func isExistingPackageDirectory(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func existingThumbnailURL(in packageURL: URL) -> URL? {
        let candidate = packageURL.appending(path: ProjectPackageLayout.thumbnailFileName)
        var info = Darwin.stat()
        let rc = candidate.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &info)
        }
        guard rc == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            return nil
        }
        return candidate
    }

    private static func createBookmark(for url: URL) -> Data? {
        guard !VolumeSpace.isUnmountedVolumePath(url),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        if let scoped = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return scoped
        }
        return try? url.bookmarkData(
            options: [.minimalBookmark],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private static func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        if let scoped = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return scoped.standardizedFileURL
        }
        if let plain = try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return plain.standardizedFileURL
        }
        return nil
    }

    private static func normalizedPackagePath(_ rawPath: String) -> String {
        LibraryPathKey.normalizedFolderPath(rawPath)
    }

    // MARK: - Hardened Atomic I/O

    private func performLockedMutation(
        _ transform: ([RecentProjectEntry]) -> [RecentProjectEntry]
    ) throws -> [RecentProjectEntry] {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)

        let lockResult: Result<[RecentProjectEntry], Error>
        do {
            lockResult = try POSIXFileLock.withExclusiveLock(at: lockFile, timeout: .seconds(5)) {
                Result {
                    let current: [RecentProjectEntry]
                    switch Self.readOutcome(from: file) {
                    case .missing:
                        current = []
                    case .loaded(let entries):
                        current = entries
                    case .corrupt:
                        // Corrupt file recovery: replace with clean v1 entries.
                        current = []
                    case .unsupportedNewerVersion(let version):
                        throw LuttyError.message(
                            "The recent projects file (version \(version)) requires a newer version of Lutty."
                        )
                    case .invalidFile(let reason):
                        throw LuttyError.message(reason)
                    }

                    let next = Array(transform(current).prefix(Self.maxEntries))
                    try writeDocument(entries: next)
                    return next
                }
            }
        } catch let error as POSIXError {
            throw LuttyError.message(
                "Could not lock recent projects store: \(error.localizedDescription)"
            )
        }
        return try lockResult.get()
    }

    private func readOutcomeWithOptionalLock() -> DiskReadOutcome {
        guard let dirStat = FileStatIdentity.stat(at: directory),
              (dirStat.mode & S_IFMT) == S_IFDIR,
              FileStatIdentity.stat(at: file) != nil || FileStatIdentity.stat(at: lockFile) != nil else {
            return Self.readOutcome(from: file)
        }
        do {
            return try POSIXFileLock.withExclusiveLock(
                at: lockFile,
                createParentDirectory: false,
                timeout: .seconds(5)
            ) {
                Self.readOutcome(from: file)
            }
        } catch {
            return Self.readOutcome(from: file)
        }
    }

    private func writeDocument(entries: [RecentProjectEntry]) throws {
        try Self.validateNotSymlink(at: directory, expectDirectory: true)
        try Self.validateNotSymlink(at: file, expectDirectory: false)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = Self.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let document = DiskDocument(schemaVersion: Self.currentSchemaVersion, entries: entries)
        var data = try encoder.encode(document)
        data.append(0x0A)
        guard data.count <= Self.maximumFileBytes else {
            throw LuttyError.message("The recent projects file exceeds the 1 MiB limit.")
        }
        try Self.writePrivateAtomicFile(data, to: file, in: directory)
    }

    private static func readOutcome(from url: URL) -> DiskReadOutcome {
        do {
            try validateNotSymlink(at: url.deletingLastPathComponent(), expectDirectory: true)
            try validateNotSymlink(at: url, expectDirectory: false)
        } catch {
            return .invalidFile(error.localizedDescription)
        }

        let data: Data
        do {
            guard let readData = try readRegularFileNoFollow(url, limit: maximumFileBytes) else {
                return .missing
            }
            data = readData
        } catch let error as LuttyError {
            return .invalidFile(error.localizedDescription)
        } catch {
            return .corrupt(error.localizedDescription)
        }

        guard !data.isEmpty else {
            return .corrupt("Recent projects file is empty.")
        }

        let document: DiskDocument
        do {
            document = try makeDecoder().decode(DiskDocument.self, from: data)
        } catch {
            return .corrupt("Invalid recent projects JSON: \(error.localizedDescription)")
        }

        if document.schemaVersion > currentSchemaVersion {
            return .unsupportedNewerVersion(document.schemaVersion)
        }
        guard document.schemaVersion >= 1 else {
            return .corrupt("Unsupported recent projects schema version \(document.schemaVersion).")
        }

        return .loaded(Array(document.entries.prefix(maxEntries)))
    }

    private static func readRegularFileNoFollow(_ url: URL, limit: Int) throws -> Data? {
        try Task.checkCancellation()
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        if descriptor < 0 {
            let code = errno
            if code == ENOENT { return nil }
            if code == ELOOP {
                throw LuttyError.message("Refusing to follow symbolic link for recent projects store.")
            }
            let reason = String(cString: strerror(code))
            throw LuttyError.message("Could not open recent projects file: \(reason).")
        }
        defer { _ = Darwin.close(descriptor) }

        var info = Darwin.stat()
        guard Darwin.fstat(descriptor, &info) == 0 else {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not inspect recent projects file: \(reason).")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw LuttyError.message("Expected a regular file for the recent projects store.")
        }
        guard info.st_size <= limit else {
            throw LuttyError.message("The recent projects file exceeds the 1 MiB limit.")
        }

        var data = Data()
        if info.st_size > 0 {
            data.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            try Task.checkCancellation()
            let requested = min(limit + 1 - data.count, buffer.count)
            let count = Darwin.read(descriptor, &buffer, requested)
            if count == 0 { return data }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                let reason = String(cString: strerror(code))
                throw LuttyError.message("Could not read recent projects file: \(reason).")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw LuttyError.message("The recent projects file exceeds the 1 MiB limit.")
    }

    private static func validateNotSymlink(at url: URL, expectDirectory: Bool) throws {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc != 0 {
            let code = errno
            if code == ENOENT { return }
            let reason = String(cString: strerror(code))
            throw LuttyError.message("Could not inspect recent projects path: \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw LuttyError.message("Refusing to access symbolic link in recent projects store.")
        }
        if expectDirectory {
            guard fileType == S_IFDIR else {
                throw LuttyError.message("Expected a directory for the recent projects store.")
            }
        } else {
            guard fileType == S_IFREG else {
                throw LuttyError.message("Expected a regular file for the recent projects store.")
            }
        }
    }

    private static func writePrivateAtomicFile(_ data: Data, to destination: URL, in directory: URL) throws {
        let tempURL = directory.appending(path: ".recent-projects-\(UUID().uuidString).tmp")
        let fd = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not create temporary recent projects file: \(reason).")
        }
        var closed = false
        var published = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !published {
                tempURL.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = Darwin.unlink(path) }
                }
            }
        }
        if Darwin.fchmod(fd, 0o600) != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not set permissions on recent projects file: \(reason).")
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
                    throw LuttyError.message("Could not write recent projects file: \(reason).")
                }
                written += count
            }
        }
        if Darwin.fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                let reason = String(cString: strerror(code))
                throw LuttyError.message("Could not flush recent projects file: \(reason).")
            }
        }
        if Darwin.close(fd) != 0 {
            closed = true
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not close recent projects file: \(reason).")
        }
        closed = true
        try validateNotSymlink(at: destination, expectDirectory: false)
        let renamed = tempURL.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
                guard let src, let dst else { errno = EINVAL; return -1 }
                return Darwin.rename(src, dst)
            }
        }
        if renamed != 0 {
            let reason = String(cString: strerror(errno))
            throw LuttyError.message("Could not publish recent projects file: \(reason).")
        }
        published = true
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
