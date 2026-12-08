import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Draft movies rendered for preview, kept in a private folder for each running app instance.
///
/// Only files this store confirmed are ever deleted. A draft is adopted with the identity its render verified
/// immediately after publication, recorded in the folder's `.owner` file, and later deleted only while its
/// name still holds that exact file. Nothing is removed recursively. Known entries are unlinked one at a time,
/// and a folder is removed only when that leaves it empty. Anything else is left where it is: a name a render
/// refused, a partial file core retained, an unconfirmed draft, staging core still owns or unknown entries.
///
/// Each instance holds an exclusive lock on its `.owner` file from the moment the file exists until it closes
/// or exits. `removeAbandoned` cleans only folders whose lock it can take, so a running instance's drafts are
/// never touched. Keep the ledger with every folder that still holds entries. Folders from earlier versions
/// have no `.owner`; they are cleaned only once their process has exited, and only of earlier draft names.
public final class UnifyDraftStore: @unchecked Sendable {
    /// A draft movie this store confirmed by identity.
    public struct Draft: Equatable, Sendable {
        public let url: URL
        public let identity: UnifyFileIdentity
        fileprivate let name: String
    }

    /// The receipt failed and Lutty could not confirm removal of the rendered movie.
    public struct AdoptionRecovery: LocalizedError, Sendable {
        public let url: URL
        fileprivate let receiptReason: String
        fileprivate let cleanupReason: String

        public var errorDescription: String? {
            "Lutty could not record the draft: \(receiptReason). \(cleanupReason) "
                + "Inspect the draft’s last verified location in Finder before removing anything: \(url.path)"
        }
    }

    public static let defaultRoot = FileManager.default.temporaryDirectory
        .appending(path: "Lutty Unify Drafts", directoryHint: .isDirectory)
    static let ownerName = ".owner"

    /// This instance's folder. Its name is random and never shown to the user.
    public let folder: URL
    private let root: URL
    private let name: String
    private let identity: UnifyFileIdentity
    private let lock = NSLock()
    /// The `.owner` file, opened with an exclusive lock; -1 once closed.
    private var owner: Int32
    private var ledgerCanAppend = true
    private var drafts: [String: UnifyFileIdentity] = [:]

    /// Create this instance's private folder under `root`, creating `root` owner-only if needed.
    /// A `root` that is a link, not a folder or owned by someone else is refused.
    public init(root: URL = defaultRoot) throws {
        if mkdir(root.path, 0o700) != 0, errno != EEXIST { throw UnifyDraftStore.failure(errno) }
        let parent = try UnifyDraftStore.openRoot(root)
        defer { Darwin.close(parent) }
        let name = "\(getpid())-\(UUID().uuidString)"
        guard mkdirat(parent, name, 0o700) == 0 else { throw UnifyDraftStore.failure(errno) }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            unlinkat(parent, name, AT_REMOVEDIR)
            throw UnifyDraftStore.failure(EPERM)
        }
        let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            let code = errno
            unlinkat(parent, name, AT_REMOVEDIR)
            throw UnifyDraftStore.failure(code)
        }
        defer { Darwin.close(directory) }
        // Created and locked in one call, so no other instance can take it for abandoned in between.
        let owner = openat(directory, UnifyDraftStore.ownerName,
                           O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_NOFOLLOW | O_APPEND | O_CLOEXEC, 0o600)
        guard owner >= 0 else {
            let code = errno
            unlinkat(parent, name, AT_REMOVEDIR)
            throw UnifyDraftStore.failure(code)
        }
        self.root = root
        self.name = name
        self.owner = owner
        folder = root.appending(path: name, directoryHint: .isDirectory)
        identity = UnifyFileIdentity(info)
    }

    deinit { close() }

    /// A fresh path in this instance's folder for the next draft. Nothing is created there.
    public func newDraftURL() -> URL { folder.appending(path: "\(UUID().uuidString).mp4") }

    /// Take ownership of the draft a render published at `url` with `identity`. Returns nil when the
    /// path or identity does not match this store. If the receipt cannot be written, removes the confirmed
    /// movie immediately or throws AdoptionRecovery with the location to inspect.
    public func adopt(_ url: URL, identity: UnifyFileIdentity) throws -> Draft? {
        try adopt(url, identity: identity, writeLedger: { Darwin.write($0, $1, $2) })
    }

    func adopt(_ url: URL, identity: UnifyFileIdentity,
               removeFile: (Int32, String) -> Int32 = { unlinkat($0, $1, 0) },
               writeLedger: (Int32, UnsafeRawPointer, Int) -> Int) throws -> Draft? {
        let name = url.lastPathComponent
        guard url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              Self.isDraftName(name) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard owner >= 0 else { return nil }
        return try withFolder { directory -> Draft? in
            guard Self.regularFile(name, in: directory) == identity else { return nil }
            let draftURL = folder.appending(path: name)
            do {
                try appendReceipt(name, identity: identity, writeLedger: writeLedger)
            } catch {
                let cleanupReason: String
                if Self.regularFile(name, in: directory) == identity {
                    if removeFile(directory, name) == 0 { throw error }
                    let code = errno
                    cleanupReason = "Lutty could not remove the movie: \(String(cString: strerror(code)))."
                } else {
                    cleanupReason = "Lutty could not confirm the draft’s identity for cleanup."
                }
                throw AdoptionRecovery(url: draftURL,
                                       receiptReason: UnifyInterruption.fileSystemReason(error) ?? error.localizedDescription,
                                       cleanupReason: cleanupReason)
            }
            drafts[name] = identity
            return Draft(url: draftURL, identity: identity, name: name)
        } ?? nil
    }

    private func appendReceipt(_ name: String, identity: UnifyFileIdentity,
                               writeLedger: (Int32, UnsafeRawPointer, Int) -> Int) throws {
        let ledger = folder.appending(path: Self.ownerName)
        guard ledgerCanAppend else { throw ExportPublication.error(EIO, at: ledger) }
        var info = stat()
        guard fstat(owner, &info) == 0 else { throw ExportPublication.error(errno, at: ledger) }
        let record = Array("\(name)\t\(Self.key(identity))\n".utf8)
        try record.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = writeLedger(owner, bytes.baseAddress! + offset, bytes.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                let code = written == 0 ? EIO : errno
                if code == EINTR { continue }
                // A later append must not turn the tail of this failed record into a valid record.
                if offset > 0 {
                    while ftruncate(owner, info.st_size) != 0 {
                        if errno == EINTR { continue }
                        ledgerCanAppend = false
                        break
                    }
                }
                throw ExportPublication.error(code, at: ledger)
            }
        }
    }

    /// Delete `draft` if its name still holds that exact file. Returns whether it was deleted.
    @discardableResult public func discard(_ draft: Draft) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        drafts[draft.name] = nil
        return withFolder { Self.unlink(draft.name, ifIdentity: draft.identity, in: $0) } ?? false
    }

    /// Delete this instance's confirmed drafts, release the folder and remove it if that leaves it empty.
    /// Anything unconfirmed stays. Safe to call more than once.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard owner >= 0 else { return }
        _ = withFolder { directory in
            for (name, identity) in drafts { Self.unlink(name, ifIdentity: identity, in: directory) }
            if Self.removeLedgerIfAlone(owner, in: directory) {
                Self.removeFolderIfEmpty(name, identity: identity, under: root)
            }
        }
        drafts = [:]
        Darwin.close(owner)
        owner = -1
    }

    /// Simulates a crash in tests: releases the lock and leaves every file in place.
    func releaseWithoutCleanup() {
        lock.lock()
        defer { lock.unlock() }
        guard owner >= 0 else { return }
        Darwin.close(owner)
        owner = -1
    }

    /// The message to show for a draft failure. Include the private path when the user may need to recover a draft.
    public static func userMessage(for error: Error, root: URL = defaultRoot) -> String {
        if let recovery = error as? AdoptionRecovery { return recovery.localizedDescription }
        let text = error.localizedDescription
        let escaped = NSRegularExpression.escapedPattern(for: root.standardizedFileURL.path)
        guard let pattern = try? NSRegularExpression(pattern: "(/private)?\(escaped)(/[^/\\s]*[^/\\s.,;:)])*") else { return text }
        return pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                withTemplate: "Lutty’s draft folder")
    }

    // MARK: Abandoned folders

    /// Remove drafts left by instances that are no longer running, and loose drafts from earlier versions not
    /// touched for an hour. A folder whose owner still holds its lock, or whose process from an earlier version
    /// is still running, is not touched. Returns the number of files removed.
    @discardableResult
    public static func removeAbandoned(in root: URL = defaultRoot, now: Date = Date()) -> Int {
        guard let parent = try? openRoot(root) else { return 0 }
        defer { Darwin.close(parent) }
        var removed = 0
        for name in entries(in: parent) ?? [] {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_uid == geteuid() else { continue }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFDIR, let pid = instanceOwner(name) {
                removed += removeAbandonedInstance(name, identity: UnifyFileIdentity(info), pid: pid, under: parent)
            } else if kind == S_IFREG, isDraftName(name),
                      Double(info.st_mtimespec.tv_sec) < now.timeIntervalSince1970 - 3600,
                      unlink(name, ifIdentity: UnifyFileIdentity(info), in: parent) {
                removed += 1
            }
        }
        return removed
    }

    private static func removeAbandonedInstance(_ name: String, identity: UnifyFileIdentity, pid: pid_t,
                                                under parent: Int32) -> Int {
        let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return 0 }
        defer { Darwin.close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, UnifyFileIdentity(info) == identity else { return 0 }
        var removed = 0
        let owner = openat(directory, ownerName, O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        if owner >= 0 {
            // The owner exited: its lock was released. Holding the lock keeps other instances out meanwhile.
            defer { Darwin.close(owner) }
            guard fstat(owner, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return 0 }
            removed += removeRecordedDrafts(owner, in: directory)
            if removeLedgerIfAlone(owner, in: directory) {
                removeFolderIfEmpty(name, identity: identity, in: parent)
            }
        } else {
            let code = errno
            // Locked by a running instance, or unreadable: leave it.
            guard code == ENOENT else { return 0 }
            // No lock file: an earlier version's folder, or one still being created. Wait for its process.
            if kill(pid, 0) == 0 || errno == EPERM { return 0 }
            for entry in entries(in: directory) ?? [] where isDraftName(entry) {
                guard let found = regularFile(entry, in: directory), unlink(entry, ifIdentity: found, in: directory)
                else { continue }
                removed += 1
            }
            removeFolderIfEmpty(name, identity: identity, in: parent)
        }
        return removed
    }

    private static func removeRecordedDrafts(_ owner: Int32, in directory: Int32) -> Int {
        var removed = 0
        var record: [UInt8] = []
        let maxRecordBytes = 256
        var overlong = false
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(owner, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return removed }
            for byte in buffer[..<count] {
                if byte == 10 {
                    if !overlong, removeRecordedDraft(record, in: directory) { removed += 1 }
                    record.removeAll(keepingCapacity: true)
                    overlong = false
                } else if record.count < maxRecordBytes {
                    record.append(byte)
                } else {
                    overlong = true
                }
            }
        }
    }

    private static func removeRecordedDraft(_ record: [UInt8], in directory: Int32) -> Bool {
        let fields = String(decoding: record, as: UTF8.self).split(separator: "\t", maxSplits: 1).map(String.init)
        guard fields.count == 2, isDraftName(fields[0]),
              let found = regularFile(fields[0], in: directory), key(found) == fields[1] else { return false }
        return unlink(fields[0], ifIdentity: found, in: directory)
    }

    // MARK: Helpers

    /// `<pid>-<UUID>`, the name of an instance folder; returns the pid.
    static func instanceOwner(_ name: String) -> pid_t? {
        guard let dash = name.firstIndex(of: "-"), let pid = pid_t(name[..<dash]), pid > 0,
              UUID(uuidString: String(name[name.index(after: dash)...])) != nil else { return nil }
        return pid
    }

    /// `<UUID>.mp4`, the name of a draft.
    static func isDraftName(_ name: String) -> Bool {
        name.hasSuffix(".mp4") && name.count == 40 && UUID(uuidString: String(name.dropLast(4))) != nil
    }

    /// The names in an open folder, read through a duplicate descriptor so the path is never reopened.
    private static func entries(in directory: Int32) -> [String]? {
        let copy = dup(directory)
        guard copy >= 0 else { return nil }
        guard let stream = fdopendir(copy) else {
            Darwin.close(copy)
            return nil
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? names : nil }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    /// Keep the ledger whenever there are survivors, so the next startup still uses identity checks.
    private static func removeLedgerIfAlone(_ owner: Int32, in directory: Int32) -> Bool {
        var info = stat()
        guard entries(in: directory) == [ownerName], fstat(owner, &info) == 0 else { return false }
        return unlink(ownerName, ifIdentity: UnifyFileIdentity(info), in: directory)
    }

    private static func key(_ identity: UnifyFileIdentity) -> String {
        "\(identity.device) \(identity.inode) \(identity.birth.tv_sec) \(identity.birth.tv_nsec)"
    }

    private static func regularFile(_ name: String, in directory: Int32) -> UnifyFileIdentity? {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return UnifyFileIdentity(info)
    }

    @discardableResult
    private static func unlink(_ name: String, ifIdentity expected: UnifyFileIdentity, in directory: Int32) -> Bool {
        guard regularFile(name, in: directory) == expected else { return false }
        return unlinkat(directory, name, 0) == 0
    }

    private static func removeFolderIfEmpty(_ name: String, identity: UnifyFileIdentity, under root: URL) {
        guard let parent = try? openRoot(root) else { return }
        defer { Darwin.close(parent) }
        removeFolderIfEmpty(name, identity: identity, in: parent)
    }

    private static func removeFolderIfEmpty(_ name: String, identity: UnifyFileIdentity, in parent: Int32) {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR,
              UnifyFileIdentity(info) == identity else { return }
        unlinkat(parent, name, AT_REMOVEDIR)
    }

    /// Opens `root` only when it is a real folder owned by this user.
    private static func openRoot(_ root: URL) throws -> Int32 {
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw failure(errno) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            Darwin.close(directory)
            throw failure(EPERM)
        }
        return directory
    }

    /// Runs `body` with a descriptor for this instance's folder, only while its path still opens that folder.
    private func withFolder<T>(_ body: (Int32) throws -> T) rethrows -> T? {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, UnifyFileIdentity(info) == identity else { return nil }
        return try body(directory)
    }

    private static func failure(_ code: Int32) -> LuttyError {
        .message("Lutty could not prepare its private draft folder: \(String(cString: strerror(code))).")
    }
}
