import CryptoKit
import Darwin
import Foundation
import LuttyFoundation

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
        guard stat(url.mediaFile.path, &info) == 0 else { return nil }
        return UnifyFileIdentity(info)
    }

    /// The identity of whatever item is at `url` (file, folder or link; links are not followed).
    package static func item(at url: URL) -> UnifyFileIdentity? { UnifyPathState.at(url).identity }

    package init(_ info: stat) {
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
package enum UnifyPathState: Equatable, Sendable {
    case missing
    case present(UnifyFileIdentity)
    case unreadable(Int32)

    package static func at(_ url: URL) -> UnifyPathState {
        var info = stat()
        if lstat(url.path, &info) == 0 { return .present(UnifyFileIdentity(info)) }
        let code = errno
        return code == ENOENT ? .missing : .unreadable(code)
    }

    package var identity: UnifyFileIdentity? {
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

    package init(_ info: stat) {
        let time = info.st_mtimespec
        identity = UnifyFileIdentity(info)
        size = Int64(info.st_size)
        modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }

    /// The confirmation shown before replacing this file. It describes what `Unify.export` does with the
    /// identity it authorizes, when the movie goes to a new name, and when recovery is needed.
    public func replacementPrompt(for destination: URL) -> (title: String, detail: String) {
        let name = destination.lastPathComponent
        let size = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let date = modified.formatted(date: .abbreviated, time: .shortened)
        return ("Replace “\(name)”?",
                "The file there now (\(size), modified \(date)) stays in place until the new video is finished, "
                    + "and then that same file is replaced, even if it was edited meanwhile. If Lutty finds a different "
                    + "file before the swap, or this disk cannot swap files safely, the video is saved under a new name. "
                    + "If the file is deleted, the video is saved as “\(name)”. If Lutty cannot verify the swap, "
                    + "it reports a recovery location to inspect.")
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

/// A publication could not be verified, so its staging folder was kept for the user. Nothing was deleted
/// and nothing unverified was presented as the movie. Always reported, even when the export was cancelled,
/// because the user must find it.
///
/// With `displaced`, a swap succeeded but its result could not be verified. `kept` then confirms that the
/// authorized file was found at `folder/movie.mp4` when reported. Otherwise inspect both locations.
/// Without `displaced`, the staged movie changed before anything was moved, and `kept` says whether the
/// original staging folder was still at `folder` when reported.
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

    package init(url: URL) {
        self.url = url
    }

    public var errorDescription: String? {
        "\(url.lastPathComponent) was replaced by another item immediately after the video was saved there, so the "
            + "video could not be confirmed. Lutty did not delete or move that item: check \(url.path)."
    }
}

/// A copy created a destination, but failed before publication was verified and may have left a file.
public struct UnifyPartialPublication: LocalizedError, Equatable, Sendable {
    public let url: URL
    package let errnoCode: Int32
    fileprivate let isCancellation: Bool

    package init(url: URL, errnoCode: Int32, isCancellation: Bool = false) {
        self.url = url
        self.errnoCode = errnoCode
        self.isCancellation = isCancellation
    }

    public var errorDescription: String? {
        let reason = isCancellation ? "export cancelled" : String(cString: strerror(errnoCode))
        return "Saving “\(url.lastPathComponent)” did not finish (\(reason)). "
            + "A file from this attempt may remain. Check \(url.path)."
    }
}

/// The renames, copies and destination checks a publication performs, replaceable in tests to inject races
/// and faults deterministically.
package struct UnifyFileSystem: Sendable {
    /// `renamex_np`: 0 on success, otherwise the `errno` it set.
    package var rename: @Sendable (_ from: URL, _ to: URL, _ flags: UInt32) -> Int32
    /// What is at the destination before each publication attempt.
    package var lookup: @Sendable (_ url: URL) -> UnifyPathState
    /// Copy the file `from`, which must be `expected`, into a new file created exclusively at `to`. Returns
    /// the new file's identity, or a failure with its errno and any possible partial output.
    package var copy: @Sendable (_ from: URL, _ expected: UnifyFileIdentity, _ to: URL) -> Result<UnifyFileIdentity, UnifyErrno>

    package init(
        rename: @escaping @Sendable (URL, URL, UInt32) -> Int32,
        lookup: @escaping @Sendable (URL) -> UnifyPathState = { UnifyPathState.at($0) },
        copy: @escaping @Sendable (URL, UnifyFileIdentity, URL) -> Result<UnifyFileIdentity, UnifyErrno> = {
            UnifyFileSystem.copyExclusively($0, expected: $1, to: $2)
        }
    ) {
        self.rename = rename
        self.lookup = lookup
        self.copy = copy
    }

    package static let live = UnifyFileSystem(rename: { from, to, flags in
        from.withUnsafeFileSystemRepresentation { source in
            to.withUnsafeFileSystemRepresentation { target in
                renamex_np(source, target, flags) == 0 ? 0 : errno
            }
        }
    })

    package static func localVolume(at url: URL) -> statfs? {
        var volume = statfs()
        guard statfs(url.path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        return volume
    }

    /// The operations that tests can interrupt or make fail deterministically.
    package struct CopyIO {
        package var write: (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) }
        package var sync: (Int32) -> Int32 = { fsync($0) }
        package var close: (Int32) -> Int32 = { Darwin.close($0) }

        package init(
            write: @escaping (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) },
            sync: @escaping (Int32) -> Int32 = { fsync($0) },
            close: @escaping (Int32) -> Int32 = { Darwin.close($0) }
        ) {
            self.write = write
            self.sync = sync
            self.close = close
        }
    }

    /// Exclusive creation lets volumes without exclusive rename or hard links publish a copy. Once
    /// opened, the file may be visible even if the transfer fails. Never unlink that public pathname:
    /// Darwin's pathname unlink could remove a replacement made after an identity check.
    package static func copyExclusively(
        _ source: URL,
        expected: UnifyFileIdentity,
        to destination: URL,
        io: CopyIO = CopyIO()
    ) -> Result<UnifyFileIdentity, UnifyErrno> {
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
package struct UnifyErrno: Error, Equatable, Sendable {
    package let code: Int32
    private var isCancellation = false
    private var partial: UnifyPartialPublication?

    package init(_ code: Int32) { self.code = code }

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

    package func checkPublication() throws {
        if let partial { throw partial }
        if isCancellation { throw CancellationError() }
    }
}

/// How an exclusive publication ended. `copied` means the movie was copied because the volume cannot
/// rename exclusively; the staged original then stays in staging for cleanup.
package enum UnifyExclusivePublication: Equatable {
    case published(UnifyFileIdentity, copied: Bool)
    case failed(Int32)
}

/// A folder created for one job's intermediate files, readable only by its owner from the moment it
/// exists. It is only ever cleaned at its original path, and only while that path is still this folder:
/// entries are deleted one by one by name and identity, never recursively, and the folder is removed only
/// when that leaves it empty. Anything else inside is left in place.
package final class UnifyPrivateFolder: @unchecked Sendable {
    package let url: URL
    package let identity: UnifyFileIdentity
    /// False on volumes that cannot store an owner or permissions.
    package let enforcesOwnership: Bool
    private let parent: URL
    private let name: String

    package init(in parent: URL, prefix: String, makeDirectory: (String, mode_t) -> Int32 = { mkdir($0, $1) }) throws {
        let name = "\(prefix)\(UUID().uuidString)"
        let url = parent.appending(path: name, directoryHint: .isDirectory)
        // Created owner-only, so no other user can read the movie or plant entries while it is rendered.
        guard makeDirectory(url.path, 0o700) == 0 else {
            let code = errno
            throw UnifyPublicationFailure("Could not create a staging folder", url: url, code: code)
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
    package convenience init(beside destination: URL, prefix: String) throws {
        let stagingParent = Self.stagingParent(beside: destination)
        guard Self.volumeEnforcesOwnership(stagingParent) else {
            throw ExportPublication.error(ENOTSUP, at: stagingParent)
        }
        try self.init(in: stagingParent, prefix: prefix)
        guard enforcesOwnership else {
            removeIfEmpty()
            throw ExportPublication.error(ENOTSUP, at: stagingParent)
        }
    }

    package static func stagingParent(beside destination: URL) -> URL {
        let parent = destination.deletingLastPathComponent()
        return volumeEnforcesOwnership(parent) ? parent : FileManager.default.temporaryDirectory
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
    package var isIntact: Bool { UnifyPathState.at(url) == .present(identity) }

    /// Delete `entry` only when it is the regular file `expected`.
    @discardableResult package func remove(_ entry: String, ifIdentity expected: UnifyFileIdentity) -> Bool {
        withFolder { folder in
            var info = stat()
            guard fstatat(folder, entry, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                  UnifyFileIdentity(info) == expected else { return false }
            return unlinkat(folder, entry, 0) == 0
        } ?? false
    }

    /// Observe a regular file only within the original staging folder.
    package func regularFile(_ entry: String) -> UnifyObservedFile? {
        withFolder { folder -> UnifyObservedFile? in
            var info = stat()
            guard fstatat(folder, entry, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else {
                return nil
            }
            return UnifyObservedFile(info)
        } ?? nil
    }

    /// Remove the folder when it is still this folder and empty. Never recursive.
    package func removeIfEmpty() {
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return }
        defer { close(directory) }
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, UnifyFileIdentity(info) == identity else { return }
        unlinkat(directory, name, AT_REMOVEDIR)
    }

    /// Removes regular files and nested Lutty staging folders left behind by an abandoned attempt inside
    /// this intact private folder, then removes this folder when empty. Never follows symlinks.
    package func removeAbandonedScratch() {
        withFolder { folder in
            Self.removeAbandonedEntries(in: folder, depth: 0)
        }
        removeIfEmpty()
    }

    private static func removeAbandonedEntries(in dirfd: Int32, depth: Int) {
        guard depth <= 2 else { return }
        let duplicate = dup(dirfd)
        guard duplicate >= 0 else { return }
        guard let directory = fdopendir(duplicate) else {
            close(duplicate)
            return
        }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            var info = stat()
            guard fstatat(dirfd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFREG {
                _ = unlinkat(dirfd, name, 0)
            } else if kind == S_IFDIR, depth < 2, name.hasPrefix(".lutty-") || name.hasPrefix("lutty-") {
                let child = openat(dirfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child >= 0 {
                    defer { close(child) }
                    removeAbandonedEntries(in: child, depth: depth + 1)
                }
                _ = unlinkat(dirfd, name, AT_REMOVEDIR)
            }
        }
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

/// Generic exclusive-publication helpers shared by LuttyCore exporters and LuttyUnify.
package enum AtomicPublication {
    /// Put the file `staged` (identity `movie`) at `url` without ever replacing anything there, and verify
    /// it immediately. Volumes that cannot rename exclusively (ExFAT returns ENOTSUP even for a free name)
    /// get an exclusive copy instead. `.failed(EEXIST)` means the name is taken.
    package static func publishExclusively(
        _ staged: URL,
        movie: UnifyFileIdentity,
        to url: URL,
        using fileSystem: UnifyFileSystem
    ) throws -> UnifyExclusivePublication {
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

    /// Checked immediately after an exclusive publication: the name must hold this file.
    package static func confirmPublished(_ movie: UnifyFileIdentity, at url: URL) throws {
        guard UnifyFileIdentity.regularFile(at: url) == movie else { throw UnifyUnconfirmedPublication(url: url) }
    }
}
