import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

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
    /// With an identity, the movie is rendered in a private staging folder. Replacement is attempted only
    /// after observing that exact file and succeeds only when both sides of the swap verify. If another item
    /// is found before swapping, the name cannot be checked, or the volume cannot swap atomically, the movie
    /// is published exclusively under a new sibling name. An unverifiable swap throws
    /// `UnifyPublicationRecovery` with a location to inspect. Inputs and the soundtrack are protected.
    /// Cancellation is honored before publication. After a successful rename its result is verified and
    /// reported, even if cancellation is pending.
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
        let replacementFiles = sources.flatMap { source in
            source.grade.pictureReplacements.map(\.sourceURL)
                + source.grade.audio.voiceReplacements.map(\.sourceURL)
        }
        let protected = sources.map(\.url) + replacementFiles + [options.audio.soundtrack].compactMap { $0 }
        if let input = protected.first(where: {
            $0.standardizedFileURL == destination.standardizedFileURL || UnifyFileIdentity.resolved($0) == authorized
        }) {
            let role = if input == options.audio.soundtrack {
                "the soundtrack"
            } else if replacementFiles.contains(input) {
                "a replacement file used by this reel"
            } else {
                "one of the selected inputs"
            }
            throw LuttyError.message("\(destination.lastPathComponent) is \(role) and cannot be replaced.")
        }
        guard destination.pathExtension.lowercased() == "mp4" else {
            throw LuttyError.message("Reels are written as .mp4 files.")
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
        result.delivery = result.delivery.published(at: publication.url)
        await progress?(1)
        return UnifyExportOutcome(result: result, replaced: publication.replaced, redirected: publication.redirected,
                                  requested: destination)
    }

    /// Publish the adopted movie in `staging` in place of `destination`, but only while `destination` is
    /// the authorized file. A missing destination is published exclusively. If the swap cannot be
    /// attempted or fails, the verified movie can be published exclusively under a sibling name. Each
    /// rename is verified immediately. An unverifiable swap preserves staging and throws
    /// `UnifyPublicationRecovery`.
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
                    return try settleSwap(staging, movie: movie, destination: destination, authorized: authorized)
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

    /// Verify both sides of the swap before allowing cleanup to remove the authorized file.
    private static func settleSwap(_ staging: UnifyStaging, movie: UnifyFileIdentity, destination: URL,
                                   authorized: UnifyFileIdentity) throws -> UnifyPublication {
        // A different staging occupant could have come from the swap or arrived afterwards. Its identity
        // cannot tell us which happened, so leave both names alone and report recovery.
        guard UnifyFileIdentity.item(at: staging.movie) == authorized else {
            throw recovery(staging, destination, displaced: true)
        }
        guard UnifyFileIdentity.item(at: destination) == movie else {
            throw recovery(staging, destination, displaced: true, expected: authorized)
        }
        staging.moviePublished()
        staging.own(authorized)
        return UnifyPublication(url: destination, replaced: true)
    }

    /// Publish the verified movie exclusively under the next free sibling name, and verify it there.
    /// Never publishes anything whose identity is not the rendered movie.
    private static func sibling(_ staging: UnifyStaging, _ destination: URL, because reason: String,
                                using fileSystem: UnifyFileSystem) throws -> UnifyPublication {
        // No swap succeeded, so nothing was displaced.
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
        try AtomicPublication.publishExclusively(staged, movie: movie, to: url, using: fileSystem)
    }

    /// Checked immediately after an exclusive publication: the name must hold this movie.
    static func confirmPublished(_ movie: UnifyFileIdentity, at url: URL) throws {
        try AtomicPublication.confirmPublished(movie, at: url)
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
