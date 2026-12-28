import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings

/// Single low-priority background drainer in the app that processes `pendingCopy` entries
/// in `shared.json` one at a time until none remain.
public actor SharedOriginalCopyDrainer {
    public static let shared = SharedOriginalCopyDrainer()

    private var worker: Task<Void, Never>?
    private var onChange: (@Sendable () -> Void)?
    /// Something was added while the worker ran, perhaps after it last looked.
    private var needsAnotherPass = false
    private let pauseWhileLockIsHeld: @Sendable () async -> Void

    /// - Parameter pauseWhileLockIsHeld: the wait before trying again while `lutty-cli` is copying.
    public init(
        pauseWhileLockIsHeld: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(10)) }
    ) {
        self.pauseWhileLockIsHeld = pauseWhileLockIsHeld
    }

    public func kick(
        store: SharedHistoryStore = .shared,
        onEntryUpdated: (@Sendable () -> Void)? = nil
    ) {
        if let onEntryUpdated {
            onChange = onEntryUpdated
        }
        guard worker == nil else {
            needsAnotherPass = true
            return
        }
        worker = Task.detached(priority: .background) { [weak self] in
            await self?.run(store: store)
        }
    }

    /// Entries that stay pending, because their card is away or the list can't be written, wait for the next `kick`.
    private func run(store: SharedHistoryStore) async {
        repeat {
            needsAnotherPass = false
            let result = await SharedOriginalCopies.drainPending(in: store, onEntryUpdated: onChange)
            // Whoever holds the lock copies these entries too, unless it is stopped first.
            if result == .lockHeld, await store.hasPendingCopies() {
                await pauseWhileLockIsHeld()
                needsAnotherPass = true
            }
        } while needsAnotherPass
        worker = nil
    }

    package func waitUntilIdle() async {
        while let worker { await worker.value }
    }
}

/// Manages APFS-cloned or verified-copied originals in `Originals/` beside `shared.json`,
/// deduplicates identical files by size then contents, skips media managed by saved projects,
/// and restores missing originals into the camera import folder (`Pictures/Lutty/…`) on open.
public enum SharedOriginalCopies: Sendable {
    /// Leave at least 10 GB free when making a real (non-cloned) copy.
    public static let minimumRemainingFreeBytes: Int64 = 10_000_000_000
    private static let tempPrefix = ".shared-copy-"
    private static let restoreTempPrefix = ".lutty-restore-"
    private static let tempSuffix = ".tmp"
    private static let staleRestoreTempAge: TimeInterval = 3600
    private static let copyChunkBytes = 256 * 1024

    /// True when `source` lives inside a saved `.luttyproj` package (such as `media/` or `takes/`).
    /// Files inside an unsaved scratch project (`ScratchProjectManager.defaultScratchRoot`) return `false`
    /// because discarding that project deletes them.
    public static func isManagedBySavedProject(
        source: URL,
        scratchRoot: URL = ScratchProjectManager.defaultScratchRoot
    ) -> Bool {
        let resolvedSource = source.mediaFile.resolvingSymlinksInPath().standardizedFileURL
        let normalizedScratch = LibraryPathKey.normalizedFolderPath(
            scratchRoot.resolvingSymlinksInPath().standardizedFileURL.path
        )

        func isUnderScratch(_ normalizedPackagePath: String) -> Bool {
            normalizedPackagePath == normalizedScratch
                || normalizedPackagePath.hasPrefix(normalizedScratch + "/")
        }

        var cursor = resolvedSource.deletingLastPathComponent()
        while cursor.path != "/" && !cursor.path.isEmpty {
            if cursor.pathExtension.caseInsensitiveCompare(ProjectPackageLayout.fileExtension) == .orderedSame {
                let packagePath = LibraryPathKey.normalizedFolderPath(cursor.path)
                return !isUnderScratch(packagePath)
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return false
    }

    /// True when `source` lives in `Caches`, `LUTTY_CACHE_DIR`, or the system temporary folder
    /// (e.g. Camera Desk Remote Shoot / Shoot mode temporary originals that Lutty cleans up automatically).
    public static func isEphemeralSource(
        _ source: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let resolvedPath = LibraryPathKey.normalizedFilePath(source.mediaFile.resolvingSymlinksInPath().standardizedFileURL.path)
        let tempPath = LibraryPathKey.normalizedFolderPath(URL.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path)
        return resolvedPath.hasPrefix(tempPath + "/") || isInCache(source, environment: environment)
    }

    /// True when `source` is in `Caches` or `LUTTY_CACHE_DIR`. Lutty and macOS delete these files without asking, so one
    /// never counts as an original that is still there.
    public static func isInCache(
        _ source: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let resolvedPath = LibraryPathKey.normalizedFilePath(source.mediaFile.resolvingSymlinksInPath().standardizedFileURL.path)
        let cachesPath = LibraryPathKey.normalizedFolderPath(URL.cachesDirectory.resolvingSymlinksInPath().standardizedFileURL.path)
        // Most disks take either letter case for the same folder.
        if resolvedPath.lowercased().hasPrefix(cachesPath.lowercased() + "/") { return true }
        if let customCache = environment["LUTTY_CACHE_DIR"], !customCache.isEmpty {
            let customPath = LibraryPathKey.normalizedFolderPath(
                URL(fileURLWithPath: customCache).resolvingSymlinksInPath().standardizedFileURL.path
            )
            if resolvedPath.lowercased().hasPrefix(customPath.lowercased() + "/") {
                return true
            }
        }
        return false
    }

    public enum DrainResult: Sendable {
        /// Nothing is left to do now. Entries on a disk that isn't connected are still pending.
        case finished
        /// Another drainer is at work.
        case lockHeld
        /// The list or `Originals/` can't be written.
        case stopped
    }

    /// Drains every `pendingCopy` entry in `store` one at a time under `Originals/.copy.lock`.
    /// A second concurrent drainer that cannot acquire `.copy.lock` immediately exits at once.
    /// After releasing the lock, re-checks `shared.json` so an entry recorded right as the drainer
    /// finished is never stranded.
    @discardableResult
    public static func drainPending(
        in store: SharedHistoryStore = .shared,
        allowClone: Bool = true,
        scratchRoot: URL = ScratchProjectManager.defaultScratchRoot,
        minimumFreeBytes: Int64 = minimumRemainingFreeBytes,
        freeSpaceProvider: @Sendable (URL) -> Int64? = { VolumeSpace.availableBytes(for: $0) },
        onEntryUpdated: (@Sendable () -> Void)? = nil
    ) async -> DrainResult {
        // Tried and left for later. None is tried twice, so this always ends.
        var waiting: Set<UUID> = []
        while true {
            guard prepareOriginalsDirectory(in: store) else { return .stopped }
            let lockFD: Int32
            switch tryAcquireCopyLockNonBlocking(in: store.originalsDirectory) {
            case .acquired(let descriptor): lockFD = descriptor
            case .held: return .lockHeld
            case .unavailable: return .stopped
            }

            do {
                defer { _ = Darwin.close(lockFD) }
                try await drainWhileLocked(
                    in: store,
                    allowClone: allowClone,
                    scratchRoot: scratchRoot,
                    minimumFreeBytes: minimumFreeBytes,
                    freeSpaceProvider: freeSpaceProvider,
                    waiting: &waiting,
                    onEntryUpdated: onEntryUpdated
                )
            } catch {
                return .stopped
            }

            // Whoever added an entry after the last read may have found the lock held, so look again now that it isn't.
            let left = await store.load().flatMap(\.sources).filter(\.pendingCopy).map(\.id)
            if waiting.isSuperset(of: left) { return .finished }
        }
    }

    private enum EntryResult {
        case copied
        /// No longer pending, without a copy.
        case settled
        /// Still pending. Another try now would fail too.
        case waiting
    }

    private static func drainWhileLocked(
        in store: SharedHistoryStore,
        allowClone: Bool,
        scratchRoot: URL,
        minimumFreeBytes: Int64,
        freeSpaceProvider: @Sendable (URL) -> Int64?,
        waiting: inout Set<UUID>,
        onEntryUpdated: (@Sendable () -> Void)?
    ) async throws {
        await cleanupOriginals(in: store)

        while true {
            let entries = await store.load().flatMap(\.sources)
            var pending: [SharedItem] = []
            for entry in entries where entry.pendingCopy && !waiting.contains(entry.id) { pending.append(entry) }
            guard !pending.isEmpty else { return }

            // Prioritise ephemeral Camera Desk sources in Caches/temp before slower card copies.
            let nextEntry = pending.first(where: { item in
                guard let path = item.originalPath, !path.isEmpty else { return false }
                return isEphemeralSource(URL(fileURLWithPath: path).mediaFile)
            }) ?? pending[0]

            let result = try await processPendingEntry(
                nextEntry,
                allEntries: entries,
                in: store,
                allowClone: allowClone,
                scratchRoot: scratchRoot,
                minimumFreeBytes: minimumFreeBytes,
                freeSpaceProvider: freeSpaceProvider
            )
            switch result {
            case .copied: onEntryUpdated?()
            case .settled: break
            case .waiting: waiting.insert(nextEntry.id)
            }
        }
    }

    /// Throws when the list can't be written. Trying the other entries would only copy files that can't be attached.
    private static func processPendingEntry(
        _ entry: SharedItem,
        allEntries: [SharedItem],
        in store: SharedHistoryStore,
        allowClone: Bool,
        scratchRoot: URL,
        minimumFreeBytes: Int64,
        freeSpaceProvider: @Sendable (URL) -> Int64?
    ) async throws -> EntryResult {
        guard let rawPath = entry.originalPath, !rawPath.isEmpty else {
            try await store.clearPendingCopy(entryID: entry.id)
            return .settled
        }
        let sourceURL = URL(fileURLWithPath: rawPath).mediaFile.standardizedFileURL
        if isManagedBySavedProject(source: sourceURL, scratchRoot: scratchRoot)
            || store.isInsideOriginalsDirectory(sourceURL)
            || SharedHistoryStore.isFinishedCopy(sourceURL, of: entry) {
            try await store.clearPendingCopy(entryID: entry.id)
            return .settled
        }

        /// A card or drive that went away may come back, so its entry waits for a later launch or share.
        func giveUp() async throws -> EntryResult {
            if VolumeSpace.isUnmountedVolumePath(sourceURL) { return .waiting }
            try await store.clearPendingCopy(entryID: entry.id)
            return .settled
        }
        let resolvedSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL

        // Open the source once and verify size and modification time against what was recorded.
        let srcFD = resolvedSource.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else { return try await giveUp() }
        defer { _ = Darwin.close(srcFD) }

        var beforeStat = Darwin.stat()
        guard Darwin.fstat(srcFD, &beforeStat) == 0,
              (beforeStat.st_mode & S_IFMT) == S_IFREG,
              beforeStat.st_size > 0,
              statMatchesRecordedCopyIdentity(beforeStat, item: entry) else {
            return try await giveUp()
        }
        let sourceSize = Int64(beforeStat.st_size)

        // 1. Deduplicate against existing kept copies: check size first, compare bytes against `srcFD` on match.
        var checkedCopyNames: Set<String> = []
        for existing in allEntries {
            guard let fileName = existing.keptCopyFileName,
                  SharedHistoryStore.isValidGeneratedCopyName(fileName),
                  checkedCopyNames.insert(fileName).inserted,
                  let existingURL = store.keptCopyURL(for: fileName),
                  let existingSize = regularFileSize(at: existingURL),
                  existingSize == sourceSize else {
                continue
            }
            if filesHaveIdenticalContents(existingURL, openDescriptor: srcFD, expectedSize: sourceSize) {
                guard descriptorStillMatches(srcFD, expected: beforeStat) else { return try await giveUp() }
                if try await store.attachExistingKeptCopy(entryID: entry.id, fileName: fileName, size: sourceSize) {
                    return .copied
                }
                guard await store.load().flatMap(\.sources).contains(where: { $0.id == entry.id && $0.pendingCopy }) else { return .settled }
            }
        }

        // 2. Stage copy to a temporary name in Originals/ from `srcFD`: fclonefileat first, then verified real copy.
        let originalsDir = store.originalsDirectory
        try SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)
        let tempURL = originalsDir.appending(path: "\(tempPrefix)\(UUID().uuidString)\(tempSuffix)")
        let finalName = makeCopyFileName(from: resolvedSource)
        var attached = false
        defer {
            if !attached {
                unlinkNoThrow(tempURL)
            }
        }

        let wasCloned = allowClone && tryCloneDescriptor(srcFD, to: tempURL, expectedSize: sourceSize, mode: 0o600)
        if wasCloned {
            guard descriptorStillMatches(srcFD, expected: beforeStat) else { return try await giveUp() }
        } else {
            guard let freeBytes = freeSpaceProvider(originalsDir),
                  freeBytes >= minimumFreeBytes,
                  freeBytes - minimumFreeBytes >= sourceSize else {
                return try await giveUp()
            }
            switch copyDescriptorVerified(from: srcFD, to: tempURL, expectedSize: sourceSize, mode: 0o600) {
            case .copied: break
            // A card pulled out stops answering a moment before its volume is gone.
            case .sourceUnreadable: return .waiting
            case .failed: return try await giveUp()
            }
            guard descriptorStillMatches(srcFD, expected: beforeStat) else { return try await giveUp() }
        }

        // 3. Rename temp -> final and persist under `.shared.json.lock`.
        attached = try await store.attachStagedKeptCopy(
            entryID: entry.id,
            stagedTempURL: tempURL,
            finalFileName: finalName,
            size: sourceSize
        )
        if attached { return .copied }
        // Its entry or copy was removed meanwhile, or the file couldn't be put in place.
        return await store.load().flatMap(\.sources).contains { $0.id == entry.id && $0.pendingCopy } ? .waiting : .settled
    }

    /// Cleans up stale `.shared-copy-*.tmp` files under `.copy.lock`, and deletes unreferenced
    /// generated-name copies only when `shared.json` is healthy and no damaged list was set aside.
    public static func cleanupOriginals(in store: SharedHistoryStore) async {
        let originalsDir = store.originalsDirectory
        guard (try? SharedHistoryStore.validateNotSymlink(
            at: originalsDir.deletingLastPathComponent(),
            expectDirectory: true
        )) != nil,
              (try? SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)) != nil,
              let contents = try? FileManager.default.contentsOfDirectory(
                  at: originalsDir,
                  includingPropertiesForKeys: nil
              ) else {
            return
        }

        let cleanupState = await store.readCopyCleanupState()
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix(tempPrefix) && name.hasSuffix(tempSuffix) {
                if regularFileSize(at: url) != nil {
                    unlinkNoThrow(url)
                }
                continue
            }
            if case .healthy(let referenced) = cleanupState,
               SharedHistoryStore.isValidGeneratedCopyName(name),
               !referenced.contains(name),
               regularFileSize(at: url) != nil {
                unlinkNoThrow(url)
            }
        }
    }

    /// Resolves the base directory where restored kept copies are placed, matching the camera import
    /// folder rule (`camera.importFolder` or `Pictures/Lutty`), while keeping tests isolated under `LUTTY_STATE_DIR`.
    /// An import folder on a drive that isn't connected can't take the file, so it goes to `Pictures/Lutty` then.
    public static func defaultRestoreBaseDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        importFolder: String? = SettingsStore.shared.optionalString(for: "camera.importFolder")
    ) -> (url: URL, isDefaultPicturesFolder: Bool) {
        if let statePath = environment["LUTTY_STATE_DIR"], !statePath.isEmpty {
            return (
                URL(fileURLWithPath: statePath, isDirectory: true)
                    .appending(path: "Restored", directoryHint: .isDirectory),
                false
            )
        }
        if environment["LUTTY_CAMERA"] != nil {
            return (
                URL.temporaryDirectory.appending(path: "Lutty Pretend Camera/Restored", directoryHint: .isDirectory),
                false
            )
        }
        if let importFolder {
            let trimmed = importFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            let folder = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
            if !trimmed.isEmpty, !VolumeSpace.isUnmountedVolumePath(folder) { return (folder, false) }
        }
        return (
            URL.picturesDirectory.appending(path: "Lutty", directoryHint: .isDirectory),
            true
        )
    }

    /// Puts a kept copy back into the camera import folder (`<base>/<YYYY-MM-DD>/<originalName>`) as a clone
    /// (falling back to a verified copy across disks), never replacing an existing different file and reusing
    /// an identical file already put back there. Opens the copy once up front so concurrent deletion cannot break it.
    public static func restoreFromKeptCopy(
        item: SharedItem,
        copyURL: URL,
        baseDirectoryOverride: URL? = nil,
        excludingPaths: Set<String> = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (url: URL, isDefaultPicturesFolder: Bool) {
        try SharedHistoryStore.validateNotSymlink(at: copyURL.deletingLastPathComponent(), expectDirectory: true)

        let copyFD = copyURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard copyFD >= 0 else {
            throw LuttyError.message("The kept copy could not be read.")
        }
        defer { _ = Darwin.close(copyFD) }

        var copyStat = Darwin.stat()
        guard Darwin.fstat(copyFD, &copyStat) == 0,
              (copyStat.st_mode & S_IFMT) == S_IFREG,
              copyStat.st_size > 0,
              item.keptCopySize.map({ $0 == Int64(copyStat.st_size) }) ?? true else {
            throw LuttyError.message("The kept copy could not be read.")
        }
        let copySize = Int64(copyStat.st_size)

        let baseInfo: (url: URL, isDefaultPicturesFolder: Bool)
        if let baseDirectoryOverride {
            baseInfo = (baseDirectoryOverride.standardizedFileURL, false)
        } else {
            baseInfo = defaultRestoreBaseDirectory(environment: environment)
        }
        let displayFolderName = baseInfo.isDefaultPicturesFolder
            ? "Pictures ▸ Lutty"
            : baseInfo.url.lastPathComponent

        let day = dayFolderName(for: item.captureDate ?? item.date)
        let targetFolder = baseInfo.url.appending(path: day, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)

        cleanupStaleRestoreTempFiles(in: targetFolder)

        let desiredName = restoredFileName(for: item, copyURL: copyURL)

        // Reuse an identical file already restored under this name or any numbered variant (including across gaps).
        for candidateURL in existingVariantURLs(for: desiredName, in: targetFolder) {
            guard !excludingPaths.contains(candidateURL.standardizedFileURL.path),
                  let stat = FileStatIdentity.stat(at: candidateURL),
                  (stat.mode & S_IFMT) == S_IFREG,
                  stat.size == copySize else {
                continue
            }
            if filesHaveIdenticalContents(candidateURL, openDescriptor: copyFD, expectedSize: copySize) {
                return (candidateURL, baseInfo.isDefaultPicturesFolder)
            }
        }

        let tempURL = targetFolder.appending(path: "\(restoreTempPrefix)\(UUID().uuidString)\(tempSuffix)")
        var published = false
        defer {
            if !published { unlinkNoThrow(tempURL) }
        }

        if !tryCloneDescriptor(copyFD, to: tempURL, expectedSize: copySize, mode: 0o644) {
            guard copyDescriptorVerified(from: copyFD, to: tempURL, expectedSize: copySize, mode: 0o644) == .copied else {
                throw LuttyError.message("Could not restore the kept copy into \(displayFolderName).")
            }
        }

        let destination = try publishNonOverwriting(
            tempURL,
            sourceFD: copyFD,
            expectedSize: copySize,
            as: desiredName,
            in: targetFolder,
            displayFolderName: displayFolderName
        )
        published = true
        return (destination.standardizedFileURL, baseInfo.isDefaultPicturesFolder)
    }

    // MARK: - Low-Level Helpers

    private static func prepareOriginalsDirectory(in store: SharedHistoryStore) -> Bool {
        let originalsDir = store.originalsDirectory
        let parentDir = originalsDir.deletingLastPathComponent()
        do {
            try SharedHistoryStore.validateNotSymlink(at: parentDir, expectDirectory: true)
            try SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)
            try FileManager.default.createDirectory(
                at: originalsDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)
            return true
        } catch {
            return false
        }
    }

    private enum CopyLock {
        case acquired(Int32)
        case held
        case unavailable
    }

    private static func tryAcquireCopyLockNonBlocking(in originalsDir: URL) -> CopyLock {
        guard (try? SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)) != nil else {
            return .unavailable
        }
        let lockURL = originalsDir.appending(path: ".copy.lock")
        let fd = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { return .unavailable }
        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(fd)
            return .unavailable
        }
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            _ = Darwin.close(fd)
            return code == EWOULDBLOCK ? .held : .unavailable
        }
        return .acquired(fd)
    }

    private static func statMatchesRecordedCopyIdentity(_ stat: Darwin.stat, item: SharedItem) -> Bool {
        if let expectedSize = item.originalFileSize, Int64(stat.st_size) != expectedSize {
            return false
        }
        if let expectedSec = item.originalModifiedSeconds {
            guard Int(stat.st_mtimespec.tv_sec) == expectedSec else { return false }
            if let expectedNsec = item.originalModifiedNanoseconds,
               Int(stat.st_mtimespec.tv_nsec) != expectedNsec {
                return false
            }
        }
        return true
    }

    private static func descriptorStillMatches(_ fd: Int32, expected: Darwin.stat) -> Bool {
        var after = Darwin.stat()
        guard Darwin.fstat(fd, &after) == 0 else { return false }
        return after.st_dev == expected.st_dev
            && after.st_ino == expected.st_ino
            && after.st_size == expected.st_size
            && after.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec
            && after.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
    }

    private static func cleanupStaleRestoreTempFiles(in folder: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for url in contents {
            let name = url.lastPathComponent
            guard name.hasPrefix(restoreTempPrefix) && name.hasSuffix(tempSuffix) else { continue }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, modified.timeIntervalSinceNow < -staleRestoreTempAge {
                unlinkNoThrow(url)
            }
        }
    }

    private static func existingVariantURLs(for desiredName: String, in folder: URL) -> [URL] {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        ) else { return [] }
        let ns = desiredName as NSString
        let stem = ns.deletingPathExtension
        let ext = ns.pathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        let prefix = "\(stem) ("

        var indexed: [(index: Int, url: URL)] = []
        for url in contents {
            let name = url.lastPathComponent
            if name == desiredName {
                indexed.append((1, url.standardizedFileURL))
                continue
            }
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { continue }
            let afterPrefix = name.dropFirst(prefix.count)
            let beforeSuffix = afterPrefix.dropLast(suffix.count)
            guard beforeSuffix.hasSuffix(")"),
                  let parsed = Int(beforeSuffix.dropLast()),
                  parsed >= 2 else { continue }
            indexed.append((parsed, url.standardizedFileURL))
        }
        indexed.sort { $0.index < $1.index }
        return indexed.map(\.url)
    }

    private static func makeCopyFileName(from source: URL) -> String {
        let rawExt = source.pathExtension.lowercased()
        let safeExt = rawExt.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? rawExt : ""
        let stem = UUID().uuidString
        return safeExt.isEmpty ? stem : "\(stem).\(safeExt)"
    }

    private static func restoredFileName(for item: SharedItem, copyURL: URL) -> String {
        if let rawPath = item.originalPath, !rawPath.isEmpty {
            let name = URL(fileURLWithPath: rawPath).mediaFile.lastPathComponent
            if !name.isEmpty, name != ".", name != "..", !name.contains("/") {
                return name
            }
        }
        return copyURL.lastPathComponent
    }

    private static func dayFolderName(for date: Date) -> String {
        let formatted = date.ISO8601Format(.iso8601Date(timeZone: .current))
        return String(formatted.prefix(10))
    }

    private static func numberedName(for name: String, index: Int) -> String {
        guard index > 1 else { return name }
        let ns = name as NSString
        let stem = ns.deletingPathExtension
        let ext = ns.pathExtension
        return ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
    }

    private static func publishNonOverwriting(
        _ tempURL: URL,
        sourceFD: Int32,
        expectedSize: Int64,
        as name: String,
        in folder: URL,
        displayFolderName: String
    ) throws -> URL {
        for index in 1...9_999 {
            let candidateName = numberedName(for: name, index: index)
            let target = folder.appending(path: candidateName)
            let exclusiveResult: (rc: Int32, err: Int32) = tempURL.withUnsafeFileSystemRepresentation { src -> (rc: Int32, err: Int32) in
                target.withUnsafeFileSystemRepresentation { dst -> (rc: Int32, err: Int32) in
                    guard let src, let dst else { return (-1, EINVAL) }
                    let rc = Darwin.renamex_np(src, dst, UInt32(RENAME_EXCL))
                    return (rc, rc == 0 ? 0 : errno)
                }
            }
            if exclusiveResult.rc == 0 { return target }
            if exclusiveResult.err == EEXIST { continue }
            guard exclusiveResult.err == ENOTSUP || exclusiveResult.err == EINVAL else {
                throw LuttyError.message("Could not restore the kept copy into \(displayFolderName).")
            }

            // Filesystem lacks RENAME_EXCL: reserve with O_EXCL and write directly into that descriptor,
            // never renaming over an existing file.
            let openResult: (fd: Int32, err: Int32) = target.withUnsafeFileSystemRepresentation { path -> (fd: Int32, err: Int32) in
                guard let path else { return (-1, EINVAL) }
                let fd = Darwin.open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
                return (fd, fd >= 0 ? 0 : errno)
            }
            if openResult.fd < 0, openResult.err == EEXIST { continue }
            guard openResult.fd >= 0 else {
                throw LuttyError.message("Could not restore the kept copy into \(displayFolderName).")
            }
            let wrote = copyFromDescriptor(
                sourceFD,
                toOpenDescriptor: openResult.fd,
                destinationURL: target,
                expectedSize: expectedSize,
                mode: 0o644
            )
            if wrote == .copied {
                unlinkNoThrow(tempURL)
                return target
            }
            unlinkNoThrow(target)
            throw LuttyError.message("Could not restore the kept copy into \(displayFolderName).")
        }
        throw LuttyError.message("Too many files share that name in \(displayFolderName).")
    }

    private static func tryCloneDescriptor(
        _ sourceFD: Int32,
        to destination: URL,
        expectedSize: Int64,
        mode: mode_t = 0o600
    ) -> Bool {
        let rc = destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
            guard let dst else { errno = EINVAL; return -1 }
            return Darwin.fclonefileat(sourceFD, AT_FDCWD, dst, 0)
        }
        guard rc == 0 else { return false }
        let chmodRC = destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
            guard let dst else { errno = EINVAL; return -1 }
            // A clone of a file locked in Finder is locked too, and could be neither renamed nor deleted.
            guard Darwin.chflags(dst, 0) == 0 else { return -1 }
            return Darwin.chmod(dst, mode)
        }
        guard chmodRC == 0, regularFileSize(at: destination) == expectedSize else {
            unlinkNoThrow(destination)
            return false
        }
        return true
    }

    private enum CopyResult {
        case copied
        case sourceUnreadable
        case failed
    }

    private static func copyDescriptorVerified(
        from sourceFD: Int32,
        to destination: URL,
        expectedSize: Int64,
        mode: mode_t = 0o600
    ) -> CopyResult {
        let dstFD = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        }
        guard dstFD >= 0 else { return .failed }
        return copyFromDescriptor(
            sourceFD,
            toOpenDescriptor: dstFD,
            destinationURL: destination,
            expectedSize: expectedSize,
            mode: mode
        )
    }

    /// Rewinds `sourceFD`, copies all bytes into `dstFD`, verifies size, sets mode, flushes and closes `dstFD`.
    /// Always closes `dstFD` before returning.
    private static func copyFromDescriptor(
        _ sourceFD: Int32,
        toOpenDescriptor dstFD: Int32,
        destinationURL: URL,
        expectedSize: Int64,
        mode: mode_t
    ) -> CopyResult {
        var closedDst = false
        defer { if !closedDst { _ = Darwin.close(dstFD) } }

        guard Darwin.lseek(sourceFD, 0, SEEK_SET) == 0 else { return .sourceUnreadable }

        var buffer = [UInt8](repeating: 0, count: copyChunkBytes)
        var totalWritten: Int64 = 0

        while true {
            let readCount = Darwin.read(sourceFD, &buffer, buffer.count)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                return .sourceUnreadable
            }
            var offset = 0
            while offset < readCount {
                let wrote = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.write(dstFD, base.advanced(by: offset), readCount - offset)
                }
                if wrote < 0 {
                    if errno == EINTR { continue }
                    return .failed
                }
                offset += wrote
                totalWritten += Int64(wrote)
            }
        }

        guard totalWritten == expectedSize else { return .failed }
        if Darwin.fchmod(dstFD, mode) != 0 { return .failed }
        if Darwin.fsync(dstFD) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP { return .failed }
        }
        let closeRC = Darwin.close(dstFD)
        closedDst = true
        guard closeRC == 0 else { return .failed }
        return regularFileSize(at: destinationURL) == expectedSize ? .copied : .failed
    }

    /// Whether `original` holds exactly what the kept `copy` does.
    static func haveSameContents(_ copy: URL, _ original: URL) -> Bool {
        guard let size = regularFileSize(at: copy) else { return false }
        let descriptor = original.resolvingSymlinksInPath().withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return false }
        defer { _ = Darwin.close(descriptor) }
        return filesHaveIdenticalContents(copy, openDescriptor: descriptor, expectedSize: size)
    }

    private static func filesHaveIdenticalContents(
        _ existingURL: URL,
        openDescriptor fdB: Int32,
        expectedSize: Int64
    ) -> Bool {
        let fdA = existingURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fdA >= 0 else { return false }
        defer { _ = Darwin.close(fdA) }

        var statA = Darwin.stat()
        var statB = Darwin.stat()
        guard Darwin.fstat(fdA, &statA) == 0,
              Darwin.fstat(fdB, &statB) == 0,
              (statA.st_mode & S_IFMT) == S_IFREG,
              (statB.st_mode & S_IFMT) == S_IFREG,
              Int64(statA.st_size) == expectedSize,
              Int64(statB.st_size) == expectedSize else {
            return false
        }
        if statA.st_dev == statB.st_dev && statA.st_ino == statB.st_ino {
            return true
        }
        guard Darwin.lseek(fdB, 0, SEEK_SET) == 0 else { return false }

        let chunk = 64 * 1024
        var bufA = [UInt8](repeating: 0, count: chunk)
        var bufB = [UInt8](repeating: 0, count: chunk)

        func readFull(_ fd: Int32, into buf: inout [UInt8], maxCount: Int) -> Int {
            var filled = 0
            while filled < maxCount {
                let n = buf.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.read(fd, base.advanced(by: filled), maxCount - filled)
                }
                if n == 0 { break }
                if n < 0 {
                    if errno == EINTR { continue }
                    return -1
                }
                filled += n
            }
            return filled
        }

        while true {
            let nA = readFull(fdA, into: &bufA, maxCount: chunk)
            let nB = readFull(fdB, into: &bufB, maxCount: chunk)
            if nA < 0 || nB < 0 || nA != nB { return false }
            if nA == 0 { return true }
            let equal = bufA.withUnsafeBytes { rawA -> Bool in
                bufB.withUnsafeBytes { rawB -> Bool in
                    guard let ptrA = rawA.baseAddress, let ptrB = rawB.baseAddress else { return false }
                    return Darwin.memcmp(ptrA, ptrB, nA) == 0
                }
            }
            if !equal { return false }
        }
    }

    private static func regularFileSize(at url: URL) -> Int64? {
        var info = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &info)
        }
        guard rc == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    private static func unlinkNoThrow(_ url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            if let path { _ = Darwin.unlink(path) }
        }
    }
}
