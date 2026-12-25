import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings

/// Serial low-priority background queue that copies shared originals into `Originals/` one at a time
/// so copying never delays or fails an export.
public actor SharedOriginalCopyQueue {
    public static let shared = SharedOriginalCopyQueue()

    private struct Job: Sendable {
        let store: SharedHistoryStore
        let entryID: UUID
        let source: URL
        let projectPath: String?
        let isEphemeralSource: Bool
        let onComplete: (@Sendable () -> Void)?
    }

    private var pending: [Job] = []
    private var worker: Task<Void, Never>?
    private var activeEntryID: UUID?
    private var activeJobTask: Task<SharedOriginalCopies.CopyOutcome, Never>?

    public init() {}

    public func enqueue(
        store: SharedHistoryStore = .shared,
        entryID: UUID,
        source: URL,
        projectPath: String?,
        onComplete: (@Sendable () -> Void)? = nil
    ) {
        let standardized = source.standardizedFileURL
        let ephemeral = SharedOriginalCopies.isEphemeralSource(standardized)
        let job = Job(
            store: store,
            entryID: entryID,
            source: standardized,
            projectPath: projectPath,
            isEphemeralSource: ephemeral,
            onComplete: onComplete
        )
        if ephemeral, let insertIndex = pending.firstIndex(where: { !$0.isEphemeralSource }) {
            pending.insert(job, at: insertIndex)
        } else {
            pending.append(job)
        }
        guard worker == nil else { return }
        worker = Task.detached(priority: .background) { [weak self] in
            await self?.drain()
        }
    }

    public func cancel(entryID: UUID) {
        pending.removeAll { $0.entryID == entryID }
        if activeEntryID == entryID {
            activeJobTask?.cancel()
        }
    }

    public func cancelAll() {
        pending.removeAll()
        activeJobTask?.cancel()
    }

    private func drain() async {
        while !pending.isEmpty {
            let job = pending.removeFirst()
            activeEntryID = job.entryID
            let task = Task.detached(priority: .background) {
                await SharedOriginalCopies.keepCopy(
                    for: job.entryID,
                    source: job.source,
                    projectPath: job.projectPath,
                    in: job.store,
                    allowRealCopy: true
                )
            }
            activeJobTask = task
            let outcome = await task.value
            activeJobTask = nil
            activeEntryID = nil
            switch outcome {
            case .reusedExisting, .cloned, .copied:
                job.onComplete?()
            case .skippedManagedByProject, .needsRealCopy, .failed:
                break
            }
        }
        worker = nil
    }
}

/// Manages APFS-cloned or verified-copied originals in `Originals/` beside `shared.json`,
/// deduplicates identical files by size then contents, skips media managed by saved projects,
/// and restores missing originals into the camera import folder (`Pictures/Lutty/…`) on open.
public enum SharedOriginalCopies: Sendable {
    /// Leave at least 10 GB free when making a real (non-cloned) copy.
    public static let minimumRemainingFreeBytes: Int64 = 10_000_000_000
    private static let tempPrefix = ".shared-copy-"
    private static let tempSuffix = ".tmp"
    private static let copyChunkBytes = 256 * 1024

    public enum CopyOutcome: Sendable, Equatable {
        case skippedManagedByProject
        case reusedExisting(fileName: String, size: Int64)
        case cloned(fileName: String, size: Int64)
        case copied(fileName: String, size: Int64)
        case needsRealCopy
        case failed
    }

    /// True when `source` lives inside a saved `.luttyproj` package (such as `media/` or `takes/`).
    /// Files inside an unsaved scratch project (`ScratchProjectManager.defaultScratchRoot`) return `false`
    /// because discarding that project deletes them.
    public static func isManagedBySavedProject(
        source: URL,
        projectPath: String?,
        scratchRoot: URL = ScratchProjectManager.defaultScratchRoot
    ) -> Bool {
        let resolvedSource = source.resolvingSymlinksInPath().standardizedFileURL
        let normalizedSource = LibraryPathKey.normalizedFilePath(resolvedSource.path)
        let normalizedScratch = LibraryPathKey.normalizedFolderPath(
            scratchRoot.resolvingSymlinksInPath().standardizedFileURL.path
        )

        func isUnderScratch(_ normalizedPackagePath: String) -> Bool {
            normalizedPackagePath == normalizedScratch
                || normalizedPackagePath.hasPrefix(normalizedScratch + "/")
        }

        // Check whether the file itself lives inside any `.luttyproj` package outside Scratch.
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

        // Also check the recorded project path if provided and saved outside Scratch.
        if let projectPath, !projectPath.isEmpty {
            let resolvedProject = URL(fileURLWithPath: projectPath).resolvingSymlinksInPath().standardizedFileURL
            if resolvedProject.pathExtension.caseInsensitiveCompare(ProjectPackageLayout.fileExtension) == .orderedSame {
                let normalizedProject = LibraryPathKey.normalizedFolderPath(resolvedProject.path)
                if !isUnderScratch(normalizedProject), normalizedSource.hasPrefix(normalizedProject + "/") {
                    return true
                }
            }
        }
        return false
    }

    /// True when `source` lives in `Caches`, `LUTTY_CACHE_DIR`, or the system temporary folder
    /// (e.g. Camera Desk Remote Shoot / Shoot mode temporary originals that Lutty cleans up automatically).
    public static func isEphemeralSource(
        _ source: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let resolvedPath = LibraryPathKey.normalizedFilePath(source.resolvingSymlinksInPath().standardizedFileURL.path)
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

    /// Ensures `entryID` has a kept copy in `store.originalsDirectory`, deduplicating by size first
    /// and byte contents only when sizes match. Uses `clonefile` first and falls back to a verified
    /// real copy (respecting `minimumFreeBytes`) when `allowRealCopy` is true.
    @discardableResult
    public static func keepCopy(
        for entryID: UUID,
        source: URL,
        projectPath: String?,
        in store: SharedHistoryStore,
        allowRealCopy: Bool = true,
        allowClone: Bool = true,
        scratchRoot: URL = ScratchProjectManager.defaultScratchRoot,
        minimumFreeBytes: Int64 = minimumRemainingFreeBytes,
        freeSpaceProvider: @Sendable (URL) -> Int64? = { VolumeSpace.availableBytes(for: $0) }
    ) async -> CopyOutcome {
        if isManagedBySavedProject(source: source, projectPath: projectPath, scratchRoot: scratchRoot) {
            return .skippedManagedByProject
        }
        if store.isInsideOriginalsDirectory(source) {
            return .failed
        }

        let originalsDir = store.originalsDirectory
        do {
            try FileManager.default.createDirectory(
                at: originalsDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return .failed
        }

        // When only a fast inline clone is allowed (CLI foreground), hand cross-volume sources off to the
        // detached worker immediately without waiting on `.copy.lock` or reading from a slow card.
        if !allowRealCopy {
            let preflightSource = source.resolvingSymlinksInPath().standardizedFileURL
            guard !VolumeSpace.isUnmountedVolumePath(preflightSource),
                  let preflightSize = regularFileSize(at: preflightSource),
                  preflightSize > 0 else {
                return .failed
            }
            if !allowClone || !sameDevice(preflightSource, originalsDir) {
                return .needsRealCopy
            }
        }

        let copyLock = originalsDir.appending(path: ".copy.lock")
        let lockTimeout: Duration = allowRealCopy ? .seconds(30) : .milliseconds(250)
        do {
            return try await POSIXFileLock.withExclusiveLockAsync(at: copyLock, timeout: lockTimeout) { () async throws -> CopyOutcome in
                cleanupLeftoverTempFiles(in: originalsDir)
                if Task.isCancelled { return .failed }

                let resolvedSource = source.resolvingSymlinksInPath().standardizedFileURL
                guard !VolumeSpace.isUnmountedVolumePath(resolvedSource),
                      let sourceSize = regularFileSize(at: resolvedSource),
                      sourceSize > 0 else {
                    return .failed
                }

                // 1. Deduplicate against existing kept copies: check size first, read bytes only when sizes match.
                let existingEntries = await store.load()
                guard existingEntries.contains(where: { $0.id == entryID }) else {
                    return .failed
                }

                var checkedCopyNames: Set<String> = []
                for existing in existingEntries {
                    if Task.isCancelled { return .failed }
                    guard let fileName = existing.keptCopyFileName,
                          checkedCopyNames.insert(fileName).inserted,
                          let existingURL = store.keptCopyURL(for: fileName),
                          let existingSize = regularFileSize(at: existingURL),
                          existingSize == sourceSize else {
                        continue
                    }
                    if filesHaveIdenticalContents(existingURL, resolvedSource) {
                        if Task.isCancelled { return .failed }
                        let attached = (try? await store.attachKeptCopy(
                            entryID: entryID,
                            fileName: fileName,
                            size: sourceSize
                        )) ?? false
                        if attached {
                            return .reusedExisting(fileName: fileName, size: sourceSize)
                        }
                        // If the entry itself was removed, stop; if only the reused copy vanished, keep checking.
                        guard await store.item(id: entryID) != nil else { return .failed }
                        continue
                    }
                }

                // 2. Stage copy to a temporary name in Originals/, clone first, then real copy fallback.
                let tempURL = originalsDir.appending(path: "\(tempPrefix)\(UUID().uuidString)\(tempSuffix)")
                let finalName = makeCopyFileName(from: resolvedSource)
                let finalURL = originalsDir.appending(path: finalName)
                var renamed = false
                defer {
                    if !renamed {
                        unlinkNoThrow(tempURL)
                    }
                }

                if Task.isCancelled { return .failed }
                let wasCloned = allowClone && tryCloneFile(from: resolvedSource, to: tempURL, expectedSize: sourceSize)
                if !wasCloned {
                    guard allowRealCopy else {
                        return .needsRealCopy
                    }
                    guard let freeBytes = freeSpaceProvider(originalsDir),
                          freeBytes >= minimumFreeBytes,
                          freeBytes - minimumFreeBytes >= sourceSize else {
                        return .failed
                    }
                    guard copyFileVerified(from: resolvedSource, to: tempURL, expectedSize: sourceSize) else {
                        return .failed
                    }
                }

                if Task.isCancelled { return .failed }
                let rc = tempURL.withUnsafeFileSystemRepresentation { src in
                    finalURL.withUnsafeFileSystemRepresentation { dst -> Int32 in
                        guard let src, let dst else { errno = EINVAL; return -1 }
                        return Darwin.rename(src, dst)
                    }
                }
                guard rc == 0 else { return .failed }
                renamed = true

                if Task.isCancelled {
                    unlinkNoThrow(finalURL)
                    return .failed
                }
                let attached = (try? await store.attachKeptCopy(
                    entryID: entryID,
                    fileName: finalName,
                    size: sourceSize
                )) ?? false
                guard attached else {
                    // Entry disappeared or attaching failed; remove the freshly created copy so no orphan stays behind.
                    unlinkNoThrow(finalURL)
                    return .failed
                }
                return wasCloned
                    ? .cloned(fileName: finalName, size: sourceSize)
                    : .copied(fileName: finalName, size: sourceSize)
            }
        } catch let error as POSIXError where !allowRealCopy && error.code == .EWOULDBLOCK {
            return .needsRealCopy
        } catch {
            return .failed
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
    /// an identical file already put back there.
    public static func restoreFromKeptCopy(
        item: SharedItem,
        copyURL: URL,
        baseDirectoryOverride: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (url: URL, isDefaultPicturesFolder: Bool) {
        let resolvedCopy = copyURL.resolvingSymlinksInPath().standardizedFileURL
        guard let copySize = regularFileSize(at: resolvedCopy), copySize > 0 else {
            throw LuttyError.message("The kept copy could not be read.")
        }

        let baseInfo: (url: URL, isDefaultPicturesFolder: Bool)
        if let baseDirectoryOverride {
            baseInfo = (baseDirectoryOverride.standardizedFileURL, false)
        } else {
            baseInfo = defaultRestoreBaseDirectory(environment: environment)
        }

        let day = dayFolderName(for: item.captureDate ?? item.date)
        let targetFolder = baseInfo.url.appending(path: day, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)

        let desiredName = restoredFileName(for: item, copyURL: resolvedCopy)

        // Reuse an identical file already restored under this name (or numbered variant).
        for index in 1...9_999 {
            let candidateName = numberedName(for: desiredName, index: index)
            let candidateURL = targetFolder.appending(path: candidateName).standardizedFileURL
            guard let stat = FileStatIdentity.stat(at: candidateURL) else { break }
            guard (stat.mode & S_IFMT) == S_IFREG else { continue }
            if stat.size == copySize, filesHaveIdenticalContents(candidateURL, resolvedCopy) {
                return (candidateURL, baseInfo.isDefaultPicturesFolder)
            }
        }

        let tempURL = targetFolder.appending(path: ".lutty-restore-\(UUID().uuidString)\(tempSuffix)")
        var published = false
        defer {
            if !published { unlinkNoThrow(tempURL) }
        }

        if !tryCloneFile(from: resolvedCopy, to: tempURL, expectedSize: copySize, mode: 0o644) {
            guard copyFileVerified(from: resolvedCopy, to: tempURL, expectedSize: copySize, mode: 0o644) else {
                throw LuttyError.message("Could not restore the kept copy.")
            }
        }

        let destination = try publishNonOverwriting(tempURL, as: desiredName, in: targetFolder)
        published = true
        return (destination.standardizedFileURL, baseInfo.isDefaultPicturesFolder)
    }

    // MARK: - Low-Level Helpers

    public static func cleanupLeftoverTempFiles(in originalsDir: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: originalsDir,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix(tempPrefix) && name.hasSuffix(tempSuffix) {
                unlinkNoThrow(url)
            }
        }
    }

    private static func makeCopyFileName(from source: URL) -> String {
        let rawExt = source.pathExtension.lowercased()
        let safeExt = rawExt.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? rawExt : ""
        let stem = UUID().uuidString
        return safeExt.isEmpty ? stem : "\(stem).\(safeExt)"
    }

    private static func restoredFileName(for item: SharedItem, copyURL: URL) -> String {
        if let rawPath = item.originalPath, !rawPath.isEmpty {
            let name = URL(fileURLWithPath: rawPath).lastPathComponent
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

    private static func publishNonOverwriting(_ tempURL: URL, as name: String, in folder: URL) throws -> URL {
        for index in 1...9_999 {
            let candidateName = numberedName(for: name, index: index)
            let target = folder.appending(path: candidateName)
            let exclusiveRC = tempURL.withUnsafeFileSystemRepresentation { src in
                target.withUnsafeFileSystemRepresentation { dst -> Int32 in
                    guard let src, let dst else { errno = EINVAL; return -1 }
                    return Darwin.renamex_np(src, dst, UInt32(RENAME_EXCL))
                }
            }
            if exclusiveRC == 0 { return target }
            if errno == EEXIST { continue }
            guard errno == ENOTSUP || errno == EINVAL else {
                throw LuttyError.message("Could not restore the kept copy into \(folder.lastPathComponent).")
            }
            let reserved = target.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return Darwin.open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
            }
            if reserved < 0, errno == EEXIST { continue }
            guard reserved >= 0 else {
                throw LuttyError.message("Could not restore the kept copy into \(folder.lastPathComponent).")
            }
            _ = Darwin.close(reserved)
            let renameRC = tempURL.withUnsafeFileSystemRepresentation { src in
                target.withUnsafeFileSystemRepresentation { dst -> Int32 in
                    guard let src, let dst else { errno = EINVAL; return -1 }
                    return Darwin.rename(src, dst)
                }
            }
            if renameRC == 0 { return target }
            unlinkNoThrow(target)
            throw LuttyError.message("Could not restore the kept copy into \(folder.lastPathComponent).")
        }
        throw LuttyError.message("Too many files share that name in \(folder.lastPathComponent).")
    }

    private static func tryCloneFile(
        from source: URL,
        to destination: URL,
        expectedSize: Int64,
        mode: mode_t = 0o600
    ) -> Bool {
        let rc = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
                guard let src, let dst else { errno = EINVAL; return -1 }
                return Darwin.clonefile(src, dst, 0)
            }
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

    private static func copyFileVerified(
        from source: URL,
        to destination: URL,
        expectedSize: Int64,
        mode: mode_t = 0o600
    ) -> Bool {
        let srcFD = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else { return false }
        defer { _ = Darwin.close(srcFD) }

        var srcInfo = Darwin.stat()
        guard Darwin.fstat(srcFD, &srcInfo) == 0,
              (srcInfo.st_mode & S_IFMT) == S_IFREG else {
            return false
        }

        let dstFD = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        }
        guard dstFD >= 0 else { return false }

        var closedDst = false
        defer { if !closedDst { _ = Darwin.close(dstFD) } }

        var buffer = [UInt8](repeating: 0, count: copyChunkBytes)
        var totalWritten: Int64 = 0

        while true {
            if Task.isCancelled { return false }
            let readCount = Darwin.read(srcFD, &buffer, buffer.count)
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
        return regularFileSize(at: destination) == expectedSize
    }

    public static func filesHaveIdenticalContents(_ a: URL, _ b: URL) -> Bool {
        let fdA = a.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC)
        }
        guard fdA >= 0 else { return false }
        defer { _ = Darwin.close(fdA) }

        let fdB = b.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC)
        }
        guard fdB >= 0 else { return false }
        defer { _ = Darwin.close(fdB) }

        var statA = Darwin.stat()
        var statB = Darwin.stat()
        guard Darwin.fstat(fdA, &statA) == 0,
              Darwin.fstat(fdB, &statB) == 0,
              (statA.st_mode & S_IFMT) == S_IFREG,
              (statB.st_mode & S_IFMT) == S_IFREG,
              statA.st_size == statB.st_size else {
            return false
        }
        if statA.st_dev == statB.st_dev && statA.st_ino == statB.st_ino {
            return true
        }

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
            if Task.isCancelled { return false }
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

    private static func sameDevice(_ a: URL, _ b: URL) -> Bool {
        var statA = Darwin.stat()
        var statB = Darwin.stat()
        let rcA = a.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.stat(path, &statA)
        }
        let rcB = b.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.stat(path, &statB)
        }
        return rcA == 0 && rcB == 0 && statA.st_dev == statB.st_dev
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
