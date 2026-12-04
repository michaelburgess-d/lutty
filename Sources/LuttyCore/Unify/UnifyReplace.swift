import Darwin
import Foundation

/// Identifies one file on disk independently of its path, so a replacement authorized for that file
/// never lands on a different file that later took its name.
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

    private init(_ info: stat) {
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        birth = info.st_birthtimespec
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode &&
            lhs.birth.tv_sec == rhs.birth.tv_sec && lhs.birth.tv_nsec == rhs.birth.tv_nsec
    }
}

/// How an export reached the disk.
public struct UnifyExportOutcome: Sendable {
    public var result: UnifyResult
    /// An existing file the user authorized was replaced.
    public var replaced: Bool
    /// Why the movie went to `result.url` instead of the chosen destination, when it did.
    public var redirected: String?
}

public extension Unify {
    /// Render to `destination`. With `authorized` nil the destination must be new and is published exclusively.
    /// With an identity, the movie is rendered in a private staging folder beside the destination and then
    /// replaces only that exact file; if it changed or vanished-and-reappeared meanwhile, the movie is
    /// published exclusively under a new sibling name instead and nothing else is touched. Inputs and the
    /// soundtrack are never replaced. Cancellation is honored until the movie is published; after that the
    /// export has succeeded and is reported as such.
    static func export(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, to destination: URL,
                       authorized: UnifyFileIdentity?,
                       progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyExportOutcome {
        guard let authorized else {
            let result = try await render(sources: sources, plan: plan, options: options, to: destination,
                                          progress: progress)
            return UnifyExportOutcome(result: result, replaced: false)
        }
        let protected = sources.map(\.url) + [options.audio.soundtrack].compactMap { $0 }
        if let input = protected.first(where: {
            $0.standardizedFileURL == destination.standardizedFileURL || UnifyFileIdentity.resolved($0) == authorized
        }) {
            throw LuttyError.message("\(destination.lastPathComponent) is \(input == options.audio.soundtrack ? "the soundtrack" : "one of the selected inputs") and cannot be replaced.")
        }
        guard UnifyFileIdentity.regularFile(at: destination) == authorized
                || UnifyFileIdentity.regularFile(at: destination) == nil else {
            throw changed(destination)
        }
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent()
            .appending(path: ".lutty-replace-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        // Only this job's folder is ever deleted: the staged movie, or the file it replaced.
        defer { try? manager.removeItem(at: folder) }
        let staged = folder.appending(path: "movie.mp4")
        var result = try await render(sources: sources, plan: plan, options: options, to: staged, progress: progress)
        try Task.checkCancellation()
        do {
            let replaced = try replace(destination, authorized: authorized, with: staged) == .replaced
            result.url = destination
            return UnifyExportOutcome(result: result, replaced: replaced)
        } catch {
            let reason = error.localizedDescription
            var names = ExportNames()
            for _ in 0..<8 {
                let alternative = names.allocate(destination)
                do {
                    try ProductionExport.publish(staged, to: alternative)
                } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                    continue
                }
                result.url = alternative
                return UnifyExportOutcome(result: result, replaced: false,
                                          redirected: "Saved as \(alternative.lastPathComponent) because \(reason)")
            }
            throw LuttyError.message("Could not save the video beside \(destination.lastPathComponent). \(reason)")
        }
    }

    enum Replacement: Equatable, Sendable {
        /// The authorized file was replaced.
        case replaced
        /// The authorized file was gone, so the movie was published there as a new file.
        case published
    }

    /// Put the finished movie at `staged` in place of `destination`, but only while `destination` is still
    /// the file the user authorized replacing. When that file is gone the movie is published exclusively.
    /// `staged` must be on the destination volume. On success the replaced file is left at `staged`
    /// for the caller to delete with its private staging folder; on failure nothing at `destination` changes.
    static func replace(_ destination: URL, authorized: UnifyFileIdentity, with staged: URL) throws -> Replacement {
        guard let current = UnifyFileIdentity.regularFile(at: destination) else {
            var info = stat()
            if lstat(destination.path, &info) == 0 { throw changed(destination) }
            do {
                try ProductionExport.publish(staged, to: destination)
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                throw changed(destination)
            }
            return .published
        }
        guard current == authorized else { throw changed(destination) }
        if try rename(staged, destination, flags: UInt32(RENAME_SWAP)) {
            // The swap is atomic; confirm it took the authorized file and undo it if something raced in.
            guard UnifyFileIdentity.regularFile(at: staged) == authorized else {
                _ = try? rename(staged, destination, flags: UInt32(RENAME_SWAP))
                throw changed(destination)
            }
            return .replaced
        }
        // Volumes without atomic swap: replace after the identity check above.
        guard try rename(staged, destination, flags: 0) else {
            throw LuttyError.message("Could not replace \(destination.lastPathComponent).")
        }
        return .replaced
    }

    private static func changed(_ destination: URL) -> LuttyError {
        .message("\(destination.lastPathComponent) changed after it was chosen for replacement.")
    }

    /// True when renamed; false when the volume does not support `flags`.
    private static func rename(_ from: URL, _ to: URL, flags: UInt32) throws -> Bool {
        let result = from.withUnsafeFileSystemRepresentation { source in
            to.withUnsafeFileSystemRepresentation { target in renamex_np(source, target, flags) }
        }
        if result == 0 { return true }
        let code = errno
        if flags != 0, code == ENOTSUP || code == EINVAL { return false }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: to.path])
    }
}
