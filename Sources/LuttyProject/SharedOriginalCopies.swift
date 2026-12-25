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

    public init() {}

    public func kick(
        store: SharedHistoryStore = .shared,
        onEntryUpdated: (@Sendable () -> Void)? = nil
    ) {
        if let onEntryUpdated {
            onChange = onEntryUpdated
        }
        guard worker == nil else { return }
        worker = Task.detached(priority: .background) { [weak self] in
            await self?.run(store: store)
        }
    }

    private func run(store: SharedHistoryStore) async {
        let notify = onChange
        await SharedOriginalCopies.drainPending(in: store, onEntryUpdated: notify)
        worker = nil
        if await store.hasPendingCopies() {
            kick(store: store, onEntryUpdated: notify)
        }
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
        let cachesPath = LibraryPathKey.normalizedFolderPath(URL.cachesDirectory.resolvingSymlinksInPath().standardizedFileURL.path)
        let tempPath = LibraryPathKey.normalizedFolderPath(URL.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path)
        if resolvedPath.hasPrefix(cachesPath + "/") || resolvedPath.hasPrefix(tempPath + "/") {
            return true
        }
        if let customCache = environment["LUTTY_CACHE_DIR"], !customCache.isEmpty {
            let customPath = LibraryPathKey.normalizedFolderPath(
                URL(fileURLWithPath: customCache).resolvingSymlinksInPath().standardizedFileURL.path
            )
            if resolvedPath.hasPrefix(customPath + "/") {
                return true
            }
        }
        return false
    }

    /// Drains every `pendingCopy` entry in `store` one at a time under `Originals/.copy.lock`.
    /// A second concurrent drainer that cannot acquire `.copy.lock` immediately exits at once.
    /// After releasing the lock, re-checks `shared.json` so an entry recorded right as the drainer
    /// finished is never stranded.
    public static func drainPending(
        in store: SharedHistoryStore = .shared,
        allowClone: Bool = true,
        scratchRoot: URL = ScratchProjectManager.defaultScratchRoot,
        minimumFreeBytes: Int64 = minimumRemainingFreeBytes,
        freeSpaceProvider: @Sendable (URL) -> Int64? = { VolumeSpace.availableBytes(for: $0) },
        onEntryUpdated: (@Sendable () -> Void)? = nil
    ) async {
        while true {
            guard prepareOriginalsDirectory(in: store) else { return }
            guard let lockFD = tryAcquireCopyLockNonBlocking(in: store.originalsDirectory) else {
                return
            }

            let madeProgress: Bool
            do {
                defer { _ = Darwin.close(lockFD) }
                madeProgress = await drainWhileLocked(
                    in: store,
                    allowClone: allowClone,
                    scratchRoot: scratchRoot,
                    minimumFreeBytes: minimumFreeBytes,
                    freeSpaceProvider: freeSpaceProvider,
                    onEntryUpdated: onEntryUpdated
                )
            }

            // Re-check after releasing `.copy.lock` so a newly added entry is never stranded.
            guard await store.hasPendingCopies() else { return }
            if !madeProgress { return }
        }
    }

    private static func drainWhileLocked(
        in store: SharedHistoryStore,
        allowClone: Bool,
        scratchRoot: URL,
        minimumFreeBytes: Int64,
        freeSpaceProvider: @Sendable (URL) -> Int64?,
        onEntryUpdated: (@Sendable () -> Void)?
    ) async -> Bool {
        await cleanupOriginals(in: store)

        var madeProgress = false
        var attemptedInPass: Set<UUID> = []

        while true {
            let entries = await store.load()
            let pending = entries.filter { $0.pendingCopy && !attemptedInPass.contains($0.id) }
            guard !pending.isEmpty else { break }

            // Prioritise ephemeral Camera Desk sources in Caches/temp before slower card copies.
            let nextEntry = pending.first(where: { item in
                guard let path = item.originalPath, !path.isEmpty else { return false }
                return isEphemeralSource(URL(fileURLWithPath: path).mediaFile)
            }) ?? pending[0]
            attemptedInPass.insert(nextEntry.id)

            let updated = await processPendingEntry(
                nextEntry,
                allEntries: entries,
                in: store,
                allowClone: allowClone,
                scratchRoot: scratchRoot,
                minimumFreeBytes: minimumFreeBytes,
                freeSpaceProvider: freeSpaceProvider
            )
            if updated {
                madeProgress = true
                onEntryUpdated?()
            } else {
                let stillPending = (await store.item(id: nextEntry.id))?.pendingCopy == true
                if !stillPending {
                    madeProgress = true
                }
            }
        }

        return madeProgress
    }

    private static func processPendingEntry(
        _ entry: SharedItem,
        allEntries: [SharedItem],
        in store: SharedHistoryStore,
        allowClone: Bool,
        scratchRoot: URL,
        minimumFreeBytes: Int64,
        freeSpaceProvider: @Sendable (URL) -> Int64?
    ) async -> Bool {
        guard let rawPath = entry.originalPath, !rawPath.isEmpty else {
            try? await store.clearPendingCopy(entryID: entry.id)
            return false
        }
        let sourceURL = URL(fileURLWithPath: rawPath).mediaFile.standardizedFileURL
        if isManagedBySavedProject(source: sourceURL, scratchRoot: scratchRoot)
            || store.isInsideOriginalsDirectory(sourceURL) {
            try? await store.clearPendingCopy(entryID: entry.id)
            return false
        }

        let resolvedSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        guard !VolumeSpace.isUnmountedVolumePath(resolvedSource) else {
            try? await store.clearPendingCopy(entryID: entry.id)
            return false
        }

        // Open the source once and verify size, modification time and inode against what was recorded.
        let srcFD = resolvedSource.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else {
            try? await store.clearPendingCopy(entryID: entry.id)
            return false
        }
        defer { _ = Darwin.close(srcFD) }

        var beforeStat = Darwin.stat()
        guard Darwin.fstat(srcFD, &beforeStat) == 0,
              (beforeStat.st_mode & S_IFMT) == S_IFREG,
              beforeStat.st_size > 0,
              statMatchesRecordedCopyIdentity(beforeStat, item: entry) else {
            try? await store.clearPendingCopy(entryID: entry.id)
            return false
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
                guard descriptorStillMatches(srcFD, expected: beforeStat) else {
                    try? await store.clearPendingCopy(entryID: entry.id)
                    return false
                }
                let attached = (try? await store.attachExistingKeptCopy(
                    entryID: entry.id,
                    fileName: fileName,
                    size: sourceSize
                )) ?? false
                if attached {
                    return true
                }
                guard (await store.item(id: entry.id))?.pendingCopy == true else {
                    return false
                }
            }
        }

        // 2. Stage copy to a temporary name in Originals/ from `srcFD`: fclonefileat first, then verified real copy.
        let originalsDir = store.originalsDirectory
        guard (try? SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)) != nil else {
            return false
        }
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
            guard descriptorStillMatches(srcFD, expected: beforeStat) else {
                try? await store.clearPendingCopy(entryID: entry.id)
                return false
            }
        } else {
            guard let freeBytes = freeSpaceProvider(originalsDir),
                  freeBytes >= minimumFreeBytes,
                  freeBytes - minimumFreeBytes >= sourceSize else {
                try? await store.clearPendingCopy(entryID: entry.id)
                return false
            }
            guard copyDescriptorVerified(from: srcFD, to: tempURL, expectedSize: sourceSize, mode: 0o600),
                  descriptorStillMatches(srcFD, expected: beforeStat) else {
                try? await store.clearPendingCopy(entryID: entry.id)
                return false
            }
        }

        // 3. Rename temp -> final and persist under `.shared.json.lock`.
        attached = (try? await store.attachStagedKeptCopy(
            entryID: entry.id,
            stagedTempURL: tempURL,
            finalFileName: finalName,
            size: sourceSize
        )) ?? false
        return attached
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
    public static func defaultRestoreBaseDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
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
        if let chosen = SettingsStore.shared.optionalString(for: "camera.importFolder") {
            let trimmed = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return (
                    URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true),
                    false
                )
            }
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
              copyStat.st_size > 0 else {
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
            guard let stat = FileStatIdentity.stat(at: candidateURL),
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
            guard copyDescriptorVerified(from: copyFD, to: tempURL, expectedSize: copySize, mode: 0o644) else {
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

    private static func tryAcquireCopyLockNonBlocking(in originalsDir: URL) -> Int32? {
        guard (try? SharedHistoryStore.validateNotSymlink(at: originalsDir, expectDirectory: true)) != nil else {
            return nil
        }
        let lockURL = originalsDir.appending(path: ".copy.lock")
        let fd = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { return nil }
        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(fd)
            return nil
        }
        while Darwin.flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            _ = Darwin.close(fd)
            return nil
        }
        return fd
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
        if let expectedInode = item.originalInode, UInt64(stat.st_ino) != expectedInode {
            return false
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
            if wrote {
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
            return Darwin.chmod(dst, mode)
        }
        guard chmodRC == 0, regularFileSize(at: destination) == expectedSize else {
            unlinkNoThrow(destination)
            return false
        }
        return true
    }

    private static func copyDescriptorVerified(
        from sourceFD: Int32,
        to destination: URL,
        expectedSize: Int64,
        mode: mode_t = 0o600
    ) -> Bool {
        let dstFD = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        }
        guard dstFD >= 0 else { return false }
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
    ) -> Bool {
        var closedDst = false
        defer { if !closedDst { _ = Darwin.close(dstFD) } }

        guard Darwin.lseek(sourceFD, 0, SEEK_SET) == 0 else { return false }

        var buffer = [UInt8](repeating: 0, count: copyChunkBytes)
        var totalWritten: Int64 = 0

        while true {
            let readCount = Darwin.read(sourceFD, &buffer, buffer.count)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                return false
            }
            var offset = 0
            while offset < readCount {
                let wrote = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.write(dstFD, base.advanced(by: offset), readCount - offset)
                }
                if wrote < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += wrote
                totalWritten += Int64(wrote)
            }
        }

        guard totalWritten == expectedSize else { return false }
        if Darwin.fchmod(dstFD, mode) != 0 { return false }
        if Darwin.fsync(dstFD) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP { return false }
        }
        let closeRC = Darwin.close(dstFD)
        closedDst = true
        guard closeRC == 0 else { return false }
        return regularFileSize(at: destinationURL) == expectedSize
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
