import CryptoKit
import Darwin
import Foundation

/// Identifies one file on disk independently of its path, so a replacement authorized for that file
/// never lands on a different file that later took its name. Editing a file in place keeps its identity;
/// a different file moved or written under the same name does not.
public struct UnifyFileIdentity: Equatable, Sendable {
    public let device: Int64
    public let inode: UInt64
    public let birth: timespec

    /// The identity of the item at `url` itself (symbolic links are not followed), when it is a regular file.
    public static func regularFile(at url: URL) -> UnifyFileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return UnifyFileIdentity(info)
    }

    /// The identity of what `url` resolves to, following symbolic links.
    public static func resolved(_ url: URL) -> UnifyFileIdentity? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return UnifyFileIdentity(info)
    }

    /// The identity of whatever item is at `url` (file, folder or link; links are not followed).
    static func item(at url: URL) -> UnifyFileIdentity? { UnifyPathState.at(url).identity }

    init(_ info: stat) {
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        birth = info.st_birthtimespec
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode &&
            lhs.birth.tv_sec == rhs.birth.tv_sec && lhs.birth.tv_nsec == rhs.birth.tv_nsec
    }
}

/// What a single `lstat` found at a path. Only `ENOENT` means nothing is there; any other failure means
/// the path could not be checked, which is never treated as free.
enum UnifyPathState: Equatable, Sendable {
    case missing
    case present(UnifyFileIdentity)
    case unreadable(Int32)

    static func at(_ url: URL) -> UnifyPathState {
        var info = stat()
        if lstat(url.path, &info) == 0 { return .present(UnifyFileIdentity(info)) }
        let code = errno
        return code == ENOENT ? .missing : .unreadable(code)
    }

    var identity: UnifyFileIdentity? {
        if case let .present(identity) = self { return identity }
        return nil
    }
}

/// A regular file observed once, so a replacement prompt can describe exactly the file it authorizes.
/// Size and date come from the same `lstat` as the identity.
public struct UnifyObservedFile: Sendable {
    public let identity: UnifyFileIdentity
    public let size: Int64
    public let modified: Date

    /// Nil when nothing is at `url` or it is not a regular file (symbolic links are not followed).
    public static func regularFile(at url: URL) -> UnifyObservedFile? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return UnifyObservedFile(info)
    }

    fileprivate init(_ info: stat) {
        let time = info.st_mtimespec
        identity = UnifyFileIdentity(info)
        size = Int64(info.st_size)
        modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }

    /// The confirmation shown before replacing this file. It describes what `Unify.export` does with the
    /// identity it authorizes: the same file is replaced even if edited in place meanwhile; another file
    /// under the name, or a volume without atomic swap, sends the movie to a new name; a deleted file is
    /// simply recreated with the movie.
    public func replacementPrompt(for destination: URL) -> (title: String, detail: String) {
        let name = destination.lastPathComponent
        let size = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let date = modified.formatted(date: .abbreviated, time: .shortened)
        return ("Replace “\(name)”?",
                "The file there now (\(size), modified \(date)) stays in place until the new video is finished, "
                    + "and then that same file is replaced, even if it was edited meanwhile. If a different file "
                    + "takes its name first, or this disk cannot swap files safely, nothing is replaced and the "
                    + "video is saved under a new name. If the file is deleted, the video is saved as “\(name)”.")
    }
}

/// What is at a chosen export destination, checked once with `lstat`.
public enum UnifyDestination: Sendable {
    /// Nothing is there: the export may only create a new file.
    case missing
    /// A regular file the user may authorize replacing.
    case regularFile(UnifyObservedFile)
    /// A folder, link or other item, which is never replaced.
    case otherItem
    /// The path could not be checked; the reason is ready to show.
    case unreadable(String)

    public static func check(_ url: URL) -> UnifyDestination {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return .missing }
            return .unreadable("Could not check \(url.lastPathComponent): \(String(cString: strerror(code))).")
        }
        return info.st_mode & S_IFMT == S_IFREG ? .regularFile(UnifyObservedFile(info)) : .otherItem
    }
}

/// How an export reached the disk.
///
/// Contract for callers: the export succeeded and the finished movie is at `result.url`, whose identity
/// was checked immediately after it was published. `redirected` is non-nil exactly when `result.url`
/// differs from `requested`; it is a complete success saved under another name, not a failure, and
/// Reveal or Open should use `result.url`. `requested` is then left exactly as it was found.
public struct UnifyExportOutcome: Sendable {
    public var result: UnifyResult
    /// An existing file the user authorized was replaced at `requested`.
    public var replaced: Bool
    /// Why the movie went to `result.url` instead of `requested`, when it did.
    public var redirected: String?
    /// The destination that was asked for.
    public var requested: URL

    public var isRedirected: Bool { redirected != nil }
}

/// A publication could not be verified, so its staging folder was kept for the user. Nothing was deleted
/// and nothing unverified was presented as the movie. Always reported, even when the export was cancelled,
/// because the user must find it.
///
/// With `displaced`, a replacement moved an item away from the destination and could not prove the
/// destination holds the finished movie with only the authorized file displaced, or put the item back;
/// whatever was moved away went to `folder` as `movie.mp4`. Without it, the staged movie changed before
/// anything was moved, and the destination was not changed. `kept` says whether that item (or the folder)
/// was still there when this was reported; otherwise `folder` is only its last known location.
public struct UnifyPublicationRecovery: LocalizedError, Sendable {
    public let destination: URL
    public let folder: URL
    public let displaced: Bool
    public let kept: Bool

    public init(destination: URL, folder: URL, displaced: Bool = true, kept: Bool = true) {
        self.destination = destination
        self.folder = folder
        self.displaced = displaced
        self.kept = kept
    }

    public var errorDescription: String? {
        let name = destination.lastPathComponent
        guard displaced else {
            return "Lutty did not save the video because the rendered copy changed before it could be saved. "
                + "\(name) was not changed. Nothing was deleted: the staging folder "
                + (kept ? "is kept at \(folder.path)." : "was last at \(folder.path), and Lutty could not confirm it is still there.")
                + " Check it before removing anything."
        }
        guard kept else {
            return "\(name) changed while it was being replaced, and Lutty could not confirm the result. "
                + "Lutty could not verify the identity of the item moved away from \(name). Inspect the destination "
                + "and the recovery location \(folder.path) before removing anything."
        }
        return "\(name) changed while it was being replaced, and Lutty could not confirm the result. "
            + "Nothing was deleted: the item moved away from \(name) is kept as movie.mp4 in "
            + "\(folder.path). Check both before removing anything."
    }
}

/// The movie was moved to `url`, but immediately afterwards something else was found there, so Lutty cannot
/// say where the movie is. Nothing was deleted or moved back. Always reported, even when cancelled.
public struct UnifyUnconfirmedPublication: LocalizedError, Sendable {
    public let url: URL

    public var errorDescription: String? {
        "\(url.lastPathComponent) was replaced by another item immediately after the video was saved there, so the "
            + "video could not be confirmed. Lutty did not delete or move that item: check \(url.path)."
    }
}

/// A copy created a destination, but failed before publication was verified and may have left a file.
public struct UnifyPartialPublication: LocalizedError, Equatable, Sendable {
    public let url: URL
    let errnoCode: Int32
    fileprivate let isCancellation: Bool

    public var errorDescription: String? {
        let reason = isCancellation ? "export cancelled" : String(cString: strerror(errnoCode))
        return "Saving “\(url.lastPathComponent)” did not finish (\(reason)). "
            + "A file from this attempt may remain. Check \(url.path)."
    }
}

/// The renames, copies and destination checks a publication performs, replaceable in tests to inject races
/// and faults deterministically.
struct UnifyFileSystem: Sendable {
    /// `renamex_np`: 0 on success, otherwise the `errno` it set.
    var rename: @Sendable (_ from: URL, _ to: URL, _ flags: UInt32) -> Int32
    /// What is at the destination before each publication attempt.
    var lookup: @Sendable (_ url: URL) -> UnifyPathState
    /// Copy the file `from`, which must be `expected`, into a new file created exclusively at `to`. Returns
    /// the new file's identity, or a failure with its errno and any possible partial output.
    var copy: @Sendable (_ from: URL, _ expected: UnifyFileIdentity, _ to: URL) -> Result<UnifyFileIdentity, UnifyErrno>

    init(rename: @escaping @Sendable (URL, URL, UInt32) -> Int32,
         lookup: @escaping @Sendable (URL) -> UnifyPathState = { UnifyPathState.at($0) },
         copy: @escaping @Sendable (URL, UnifyFileIdentity, URL) -> Result<UnifyFileIdentity, UnifyErrno> = {
             UnifyFileSystem.copyExclusively($0, expected: $1, to: $2)
         }) {
        self.rename = rename
        self.lookup = lookup
        self.copy = copy
    }

    static let live = UnifyFileSystem(rename: { from, to, flags in
        from.withUnsafeFileSystemRepresentation { source in
            to.withUnsafeFileSystemRepresentation { target in
                renamex_np(source, target, flags) == 0 ? 0 : errno
            }
        }
    })

    static func localVolume(at url: URL) -> statfs? {
        var volume = statfs()
        guard statfs(url.path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        return volume
    }

    /// The operations that tests can interrupt or make fail deterministically.
    struct CopyIO {
        var write: (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) }
        var sync: (Int32) -> Int32 = { fsync($0) }
        var close: (Int32) -> Int32 = { Darwin.close($0) }
    }

    /// Exclusive creation lets volumes without exclusive rename or hard links publish a copy. Once
    /// opened, the file may be visible even if the transfer fails. Never unlink that public pathname:
    /// Darwin's pathname unlink could remove a replacement made after an identity check.
    static func copyExclusively(_ source: URL, expected: UnifyFileIdentity,
                                to destination: URL, io: CopyIO = CopyIO()) -> Result<UnifyFileIdentity, UnifyErrno> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { return .failure(UnifyErrno(errno)) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0 else { return .failure(UnifyErrno(errno)) }
        guard info.st_mode & S_IFMT == S_IFREG, UnifyFileIdentity(info) == expected else {
            return .failure(UnifyErrno(ESTALE))
        }

        guard !Task.isCancelled else { return .failure(.cancelled) }
        let output = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard output >= 0 else { return .failure(UnifyErrno(errno)) }

        // A network client can derive its inode from the path, so different bytes may be served
        // under the same inode and coarse birth time. Verify the written bytes on those volumes.
        var volume = statfs()
        let remote = fstatfs(output, &volume) != 0 || volume.f_flags & UInt32(MNT_LOCAL) == 0
        var digest = remote ? SHA256() : nil
        let transferFailure = transfer(input, to: output, io: io, digest: &digest)
        // ExFAT may change the inode on first allocation. Measure the descriptor after transfer and
        // before closing it. On failure, a known zero link count proves that this file has been removed.
        let measured = fstat(output, &info) == 0
        let measureFailure = measured ? nil : UnifyErrno(errno)
        let closeFailure = io.close(output) == 0 ? nil : UnifyErrno(errno)
        if let error = transferFailure ?? measureFailure ?? closeFailure ?? (Task.isCancelled ? .cancelled : nil) {
            return .failure(measured && info.st_nlink == 0 ? error : error.retaining(at: destination))
        }
        let identity = UnifyFileIdentity(info)
        if let digest {
            return verifyRemoteCopy(at: destination, written: identity, size: info.st_size, digest: digest.finalize())
                .mapError { $0.retaining(at: destination) }
        }
        return .success(identity)
    }

    private static func verifyRemoteCopy(at url: URL, written: UnifyFileIdentity, size: Int64,
                                         digest: SHA256.Digest) -> Result<UnifyFileIdentity, UnifyErrno> {
        guard written.inode != 0, size >= 0 else { return .failure(UnifyErrno(ESTALE)) }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(UnifyErrno(errno)) }
        defer { Darwin.close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0 else { return .failure(UnifyErrno(errno)) }
        let reopened = UnifyFileIdentity(info)
        // Some servers report a change time as birth time. Closing and reopening can refresh it.
        // Require the same device and inode across close, then verify the bytes and the reopened identity.
        guard info.st_mode & S_IFMT == S_IFREG, reopened.device == written.device, reopened.inode == written.inode,
              info.st_size == size else { return .failure(UnifyErrno(ESTALE)) }

        var received = SHA256()
        var remaining = size
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        while remaining > 0 {
            guard !Task.isCancelled else { return .failure(.cancelled) }
            let bytes = Int(min(Int64(buffer.count), remaining))
            let count = read(fd, &buffer, bytes)
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                return .failure(UnifyErrno(code))
            }
            guard count > 0 else { return .failure(UnifyErrno(ESTALE)) }
            buffer.withUnsafeBytes { received.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
            remaining -= Int64(count)
        }

        guard !Task.isCancelled else { return .failure(.cancelled) }
        guard fstat(fd, &info) == 0 else { return .failure(UnifyErrno(errno)) }
        guard UnifyFileIdentity(info) == reopened, info.st_size == size,
              received.finalize() == digest, let published = UnifyObservedFile.regularFile(at: url),
              published.identity == reopened, published.size == size else { return .failure(UnifyErrno(ESTALE)) }
        return .success(reopened)
    }

    private static func transfer(_ input: Int32, to output: Int32, io: CopyIO, digest: inout SHA256?) -> UnifyErrno? {
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
        return buffer.withUnsafeMutableBytes { bytes in
            let base = bytes.baseAddress!
            while !Task.isCancelled {
                let count = read(input, base, bytes.count)
                if count == 0 { break }
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    return UnifyErrno(code)
                }
                var offset = 0
                while offset < count {
                    guard !Task.isCancelled else { return .cancelled }
                    let written = io.write(output, base + offset, count - offset)
                    if written <= 0 {
                        let code = written == 0 ? EIO : errno
                        if code == EINTR { continue }
                        return UnifyErrno(code)
                    }
                    offset += written
                }
                digest?.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
            }

            // A single device call may still block. Check again before each flush attempt and check
            // after close before returning success.
            while !Task.isCancelled {
                if io.sync(output) == 0 { return nil }
                let code = errno
                if code != EINTR { return UnifyErrno(code) }
            }
            return .cancelled
        }
    }
}

/// An errno, plus the distinction between a clean task cancellation and a possibly retained copy.
struct UnifyErrno: Error, Equatable, Sendable {
    let code: Int32
    private var isCancellation = false
    private var partial: UnifyPartialPublication?

    init(_ code: Int32) { self.code = code }

    fileprivate static var cancelled: Self {
        var error = Self(ECANCELED)
        error.isCancellation = true
        return error
    }

    fileprivate func retaining(at url: URL) -> Self {
        var error = self
        error.partial = UnifyPartialPublication(url: url, errnoCode: code, isCancellation: isCancellation)
        return error
    }

    fileprivate func checkPublication() throws {
        if let partial { throw partial }
        if isCancellation { throw CancellationError() }
    }
}

/// How an exclusive publication ended. `copied` means the movie was copied because the volume cannot
/// rename exclusively; the staged original then stays in staging for cleanup.
enum UnifyExclusivePublication: Equatable {
    case published(UnifyFileIdentity, copied: Bool)
    case failed(Int32)
}

/// A folder created for one job's intermediate files, readable only by its owner from the moment it
/// exists. It is only ever cleaned at its original path, and only while that path is still this folder:
/// entries are deleted one by one by name and identity, never recursively, and the folder is removed only
/// when that leaves it empty. Anything else inside is left in place.
final class UnifyPrivateFolder: @unchecked Sendable {
    let url: URL
    let identity: UnifyFileIdentity
    /// False on volumes that cannot store an owner or permissions.
    let enforcesOwnership: Bool
    private let parent: URL
    private let name: String

    init(in parent: URL, prefix: String) throws {
        let name = "\(prefix)\(UUID().uuidString)"
        let url = parent.appending(path: name, directoryHint: .isDirectory)
        // Created owner-only, so no other user can read the movie or plant entries while it is rendered.
        guard mkdir(url.path, 0o700) == 0 else {
            let code = errno
            throw LuttyError.message("Could not create a staging folder in \(parent.path): \(String(cString: strerror(code))).")
        }
        var info = stat()
        let enforces = Self.volumeEnforcesOwnership(url)
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              !enforces || (info.st_uid == geteuid() && info.st_mode & 0o077 == 0) else {
            throw LuttyError.message("Could not create a private staging folder in \(parent.path).")
        }
        self.name = name
        self.parent = parent
        self.url = url
        enforcesOwnership = enforces
        identity = UnifyFileIdentity(info)
    }

    /// Remote volumes can synthesize file identities or report permissions they cannot enforce.
    /// Keep writer scratch local. ExFAT and other volumes ignoring ownership also need local staging.
    convenience init(beside destination: URL, prefix: String) throws {
        let parent = destination.deletingLastPathComponent()
        let stagingParent = Self.volumeEnforcesOwnership(parent) ? parent : FileManager.default.temporaryDirectory
        guard Self.volumeEnforcesOwnership(stagingParent) else {
            throw ExportPublication.error(ENOTSUP, at: stagingParent)
        }
        try self.init(in: stagingParent, prefix: prefix)
        guard enforcesOwnership else {
            removeIfEmpty()
            throw ExportPublication.error(ENOTSUP, at: stagingParent)
        }
    }

    private static func volumeEnforcesOwnership(_ url: URL) -> Bool {
        guard let volume = UnifyFileSystem.localVolume(at: url),
              volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0 else { return false }
        return !["msdos", "exfat"].contains(fileSystemType(volume))
    }

    private static func fileSystemType(_ volume: statfs) -> String {
        withUnsafeBytes(of: volume.f_fstypename) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// True while the original path is still this folder.
    var isIntact: Bool { UnifyPathState.at(url) == .present(identity) }

    /// Delete `entry` only when it is the regular file `expected`.
    @discardableResult func remove(_ entry: String, ifIdentity expected: UnifyFileIdentity) -> Bool {
        withFolder { folder in
            var info = stat()
            guard fstatat(folder, entry, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                  UnifyFileIdentity(info) == expected else { return false }
            return unlinkat(folder, entry, 0) == 0
        } ?? false
    }

    /// Observe a regular file only within the original staging folder.
    func regularFile(_ entry: String) -> UnifyObservedFile? {
        withFolder { folder -> UnifyObservedFile? in
            var info = stat()
            guard fstatat(folder, entry, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else {
                return nil
            }
            return UnifyObservedFile(info)
        } ?? nil
    }

    /// Remove the folder when it is still this folder and empty. Never recursive.
    func removeIfEmpty() {
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return }
        defer { close(directory) }
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, UnifyFileIdentity(info) == identity else { return }
        unlinkat(directory, name, AT_REMOVEDIR)
    }

    /// Runs `body` with a descriptor for the folder, only while the original path still opens this folder.
    private func withFolder<T>(_ body: (Int32) -> T) -> T? {
        let folder = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, UnifyFileIdentity(info) == identity else { return nil }
        return body(folder)
    }
}

/// The private staging folder for a replacement. It owns only the movie rendered into it,
/// until that movie is published, and the authorized file a verified swap displaced. Cleanup deletes
/// those by identity at `movie.mp4` and removes the folder only when that leaves it empty. A preserved
/// folder is never touched again.
final class UnifyStaging {
    static let movieName = "movie.mp4"

    private let directory: UnifyPrivateFolder
    private(set) var folder: URL
    private(set) var movieIdentity: UnifyFileIdentity?
    private var owned: [UnifyFileIdentity] = []
    private(set) var preserved = false

    var movie: URL { folder.appending(path: Self.movieName) }
    var folderIsOriginal: Bool { UnifyFileIdentity.item(at: folder) == directory.identity }

    init(beside destination: URL) throws {
        directory = try UnifyPrivateFolder(beside: destination, prefix: ".lutty-replace-")
        folder = directory.url
    }

    /// Record the rendered movie by the identity its render verified right after writing it here, so only
    /// that exact file is published or deleted as this job's movie.
    func adoptMovie(_ identity: UnifyFileIdentity) throws {
        guard UnifyFileIdentity.regularFile(at: movie) == identity else {
            throw LuttyError.message("The rendered video changed in its staging folder before it could be saved.")
        }
        movieIdentity = identity
        owned.append(identity)
    }

    /// Allow cleanup to delete `identity` (the authorized file a verified swap displaced).
    func own(_ identity: UnifyFileIdentity) { owned.append(identity) }

    /// The movie now lives at its published name; cleanup must never delete it.
    func moviePublished() {
        guard let movieIdentity else { return }
        owned.removeAll { $0 == movieIdentity }
    }

    /// Keep everything for the user to inspect, under a visible name in the staging parent when possible.
    func preserve(for destination: URL) -> URL {
        guard !preserved else { return folder }
        preserved = true
        guard directory.isIntact else { return folder }
        let stem = destination.deletingPathExtension().lastPathComponent
        let visible = folder.deletingLastPathComponent()
            .appending(path: "Lutty Recovery \(stem) \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let moved = folder.withUnsafeFileSystemRepresentation { source in
            visible.withUnsafeFileSystemRepresentation { target in renamex_np(source, target, UInt32(RENAME_EXCL)) }
        }
        if moved == 0 { folder = visible }
        return folder
    }

    func finish() {
        guard !preserved else { return }
        for identity in owned {
            if directory.remove(Self.movieName, ifIdentity: identity) { break }
        }
        directory.removeIfEmpty()
    }
}

/// Where a staged movie ended up.
struct UnifyPublication: Equatable {
    var url: URL
    var replaced: Bool
    var redirected: String?
}

/// Newest-first export rows trimmed to a limit. Only finished rows are dropped, oldest first; rows still
/// running are always kept, so their progress, cancel button and job stay attached.
public enum UnifyExportHistory {
    public static func trimmed<Row>(_ rows: [Row], limit: Int, isActive: (Row) -> Bool) -> [Row] {
        var excess = rows.count - limit
        guard excess > 0 else { return rows }
        var kept: [Row] = []
        kept.reserveCapacity(rows.count)
        for row in rows.reversed() {
            if excess > 0, !isActive(row) {
                excess -= 1
                continue
            }
            kept.append(row)
        }
        return kept.reversed()
    }
}

public extension Unify {
    /// Render to `destination`. With `authorized` nil the destination must be new and is published exclusively.
    /// With an identity, the movie is rendered in a private staging folder and then atomically swapped with
    /// only that exact file. If another item has the name, the name cannot be
    /// checked, the volume cannot swap atomically, or a swap took anything else, the movie is published
    /// exclusively under a new sibling name and the other item is put back and verified, or kept in a
    /// recovery folder. Inputs and the soundtrack are never replaced. Cancellation is honored until the
    /// movie is published; after that the export has succeeded and is reported as such.
    static func export(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                       authorized: UnifyFileIdentity?,
                       progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyExportOutcome {
        try await export(sources: sources, plan: plan, options: options, to: destination, authorized: authorized,
                         fileSystem: .live, progress: progress)
    }
}

extension Unify {
    static func export(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                       authorized: UnifyFileIdentity?, fileSystem: UnifyFileSystem,
                       progress: (@Sendable (Double) async -> Void)?) async throws -> UnifyExportOutcome {
        guard let authorized else {
            let result = try await render(sources: sources, plan: plan, options: options, to: destination,
                                          progress: progress)
            return UnifyExportOutcome(result: result, replaced: false, requested: destination)
        }
        let protected = sources.map(\.url) + [options.audio.soundtrack].compactMap { $0 }
        if let input = protected.first(where: {
            $0.standardizedFileURL == destination.standardizedFileURL || UnifyFileIdentity.resolved($0) == authorized
        }) {
            throw LuttyError.message("\(destination.lastPathComponent) is \(input == options.audio.soundtrack ? "the soundtrack" : "one of the selected inputs") and cannot be replaced.")
        }
        guard destination.pathExtension.lowercased() == "mp4" else {
            throw LuttyError.message("Unify videos are written as .mp4 files.")
        }
        let staging = try UnifyStaging(beside: destination)
        defer { staging.finish() }
        // The render reports completion only for the movie it verified in staging; 1 is reported once the
        // movie is published at its final name.
        let capped: (@Sendable (Double) async -> Void)? = progress.map { report in
            { @Sendable (fraction: Double) async in await report(min(fraction, 0.995)) }
        }
        let staged = try await renderVerified(sources: sources, plan: plan, options: options, to: staging.movie,
                                              progress: capped)
        try staging.adoptMovie(staged.identity)
        try Task.checkCancellation()
        // Copy fallback can still be cancelled. Once a rename succeeds, settle it before returning.
        let publication = try publish(staging, replacing: destination, authorized: authorized, using: fileSystem)
        var result = staged.result
        result.url = publication.url
        await progress?(1)
        return UnifyExportOutcome(result: result, replaced: publication.replaced, redirected: publication.redirected,
                                  requested: destination)
    }

    /// Publish the adopted movie in `staging` in place of `destination`, but only while `destination` is
    /// the authorized file. A missing destination is published exclusively. Every other case publishes the
    /// verified movie exclusively under a sibling name. Each rename is verified immediately. Throws
    /// `UnifyPublicationRecovery`, preserving the staging folder, when a swap displaced something and the
    /// result could not be verified.
    static func publish(_ staging: UnifyStaging, replacing destination: URL, authorized: UnifyFileIdentity,
                        using fileSystem: UnifyFileSystem) throws -> UnifyPublication {
        guard let movie = staging.movieIdentity else {
            throw LuttyError.message("The rendered video is missing from its staging folder.")
        }
        let staged = staging.movie
        let name = destination.lastPathComponent
        // A second pass happens only when the destination vanished just before the swap and nothing moved.
        for _ in 0..<2 {
            // Only the movie this job rendered is ever swapped in or published.
            guard UnifyFileIdentity.item(at: staged) == movie else {
                throw recovery(staging, destination, displaced: false)
            }
            switch fileSystem.lookup(destination) {
            case let .unreadable(code):
                return try sibling(staging, destination, because: "\(name) could not be checked (\(describe(code)))",
                                   using: fileSystem)
            case .missing:
                switch try publishExclusively(staged, movie: movie, to: destination, using: fileSystem) {
                case let .published(_, copied):
                    if !copied { staging.moviePublished() }
                    return UnifyPublication(url: destination, replaced: false)
                case .failed(EEXIST):
                    return try sibling(staging, destination, because: changedReason(destination), using: fileSystem)
                case let .failed(code):
                    throw UnifyPublicationFailure("Could not save \(name)", url: destination, code: code)
                }
            case let .present(current):
                guard current == authorized else {
                    return try sibling(staging, destination, because: changedReason(destination), using: fileSystem)
                }
                let code = fileSystem.rename(staged, destination, UInt32(RENAME_SWAP))
                if code == 0 {
                    return try settleSwap(staging, movie: movie, destination: destination, authorized: authorized,
                                          using: fileSystem)
                }
                // A failed swap moves nothing; retry only when the authorized file is now simply gone.
                if UnifyPathState.at(destination) == .missing, UnifyFileIdentity.item(at: staged) == movie { continue }
                let reason = code == ENOTSUP || code == EINVAL || code == EXDEV
                    ? "this volume cannot replace \(name) atomically"
                    : "\(name) could not be replaced (\(describe(code)))"
                return try sibling(staging, destination, because: reason, using: fileSystem)
            }
        }
        return try sibling(staging, destination, because: changedReason(destination), using: fileSystem)
    }

    /// Verify a swap immediately: the destination must hold this movie and the staging path the authorized
    /// file. If the authorized file was displaced but the destination no longer holds the movie, the
    /// original is kept for recovery. If anything else was displaced, it is swapped back only while the
    /// destination still holds this movie, and both sides are verified before the movie goes anywhere else.
    private static func settleSwap(_ staging: UnifyStaging, movie: UnifyFileIdentity, destination: URL,
                                   authorized: UnifyFileIdentity, using fileSystem: UnifyFileSystem) throws -> UnifyPublication {
        let staged = staging.movie
        let displaced = UnifyFileIdentity.item(at: staged)
        let published = UnifyFileIdentity.item(at: destination)
        if displaced == authorized {
            guard published == movie else {
                throw recovery(staging, destination, displaced: true, expected: authorized)
            }
            staging.moviePublished()
            staging.own(authorized)
            return UnifyPublication(url: destination, replaced: true)
        }
        guard let displaced, published == movie,
              fileSystem.rename(staged, destination, UInt32(RENAME_SWAP)) == 0,
              UnifyFileIdentity.item(at: staged) == movie, UnifyFileIdentity.item(at: destination) == displaced else {
            throw recovery(staging, destination, displaced: true)
        }
        return try sibling(staging, destination, because: changedReason(destination), using: fileSystem)
    }

    /// Publish the verified movie exclusively under the next free sibling name, and verify it there.
    /// Never publishes anything whose identity is not the rendered movie.
    private static func sibling(_ staging: UnifyStaging, _ destination: URL, because reason: String,
                                using fileSystem: UnifyFileSystem) throws -> UnifyPublication {
        // Reached before any swap, or after a swap-back verified the destination, so nothing is displaced.
        guard let movie = staging.movieIdentity, UnifyFileIdentity.item(at: staging.movie) == movie else {
            throw recovery(staging, destination, displaced: false)
        }
        var names = ExportNames(reserving: [destination])
        for _ in 0..<8 {
            let alternative = names.allocate(destination)
            switch try publishExclusively(staging.movie, movie: movie, to: alternative, using: fileSystem) {
            case .failed(EEXIST):
                continue
            case let .failed(code):
                throw UnifyPublicationFailure(
                    "Could not save the video as \(alternative.lastPathComponent) beside \(destination.lastPathComponent) "
                        + "after \(reason)", url: alternative, code: code)
            case let .published(_, copied):
                if !copied { staging.moviePublished() }
                return UnifyPublication(url: alternative, replaced: false,
                                        redirected: "Saved as \(alternative.lastPathComponent) because \(reason).")
            }
        }
        throw UnifyPublicationFailure("Could not find a free name beside \(destination.lastPathComponent) after \(reason)",
                                      url: destination, code: EEXIST)
    }

    /// Put the movie `staged` (identity `movie`) at `url` without ever replacing anything there, and verify
    /// it immediately. Volumes that cannot rename exclusively (ExFAT returns ENOTSUP even for a free name)
    /// get an exclusive copy instead. `.failed(EEXIST)` means the name is taken.
    static func publishExclusively(_ staged: URL, movie: UnifyFileIdentity, to url: URL,
                                   using fileSystem: UnifyFileSystem) throws -> UnifyExclusivePublication {
        guard UnifyFileIdentity.regularFile(at: staged) == movie else { return .failed(ESTALE) }
        let code = fileSystem.rename(staged, url, UInt32(RENAME_EXCL))
        if code == 0 {
            try confirmPublished(movie, at: url)
            return .published(movie, copied: false)
        }
        guard code == ENOTSUP || code == EINVAL || code == EXDEV else { return .failed(code) }
        switch fileSystem.copy(staged, movie, url) {
        case let .success(copy):
            try confirmPublished(copy, at: url)
            return .published(copy, copied: true)
        case let .failure(error):
            try error.checkPublication()
            return .failed(error.code)
        }
    }

    /// Checked immediately after an exclusive publication: the name must hold this movie.
    static func confirmPublished(_ movie: UnifyFileIdentity, at url: URL) throws {
        guard UnifyFileIdentity.regularFile(at: url) == movie else { throw UnifyUnconfirmedPublication(url: url) }
    }

    /// Keep the staging folder and report where it, or what a swap moved into it, was last seen.
    private static func recovery(_ staging: UnifyStaging, _ destination: URL,
                                 displaced: Bool, expected: UnifyFileIdentity? = nil) -> UnifyPublicationRecovery {
        let folder = staging.preserve(for: destination)
        let kept = staging.folderIsOriginal && (!displaced || expected.map {
            UnifyFileIdentity.item(at: staging.movie) == $0
        } == true)
        return UnifyPublicationRecovery(destination: destination, folder: folder, displaced: displaced, kept: kept)
    }

    private static func changedReason(_ destination: URL) -> String {
        "\(destination.lastPathComponent) changed after it was chosen for replacement"
    }

    private static func describe(_ code: Int32) -> String { String(cString: strerror(code)) }
}
