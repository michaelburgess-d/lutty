@preconcurrency import AVFoundation
import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

// Where a Unify export may write: new paths are exclusive, a replacement is checked by identity and staged in
// private, inputs are protected, and cancelling cleans up.

private struct Fixture {
    let directory: URL
    let sources: [UnifySource]
    let options: UnifyOptions
    let plan: UnifyPlan
    let target: URL
    let sentinel: URL

    init() async throws {
        directory = try scratchFolder()
        var sources: [UnifySource] = []
        for index in 0..<2 {
            let url = directory.appending(path: "photo\(index).png")
            let gray = UInt8(80 + index * 80)
            try ImageTestFixture.writeSolidPNG(to: url, width: 64, height: 48, rgba: (gray, gray, gray, 255))
            sources.append(UnifySource(url: url))
        }
        self.sources = sources
        var options = draftOptions()
        options.photoSeconds = 1
        self.options = options
        plan = try await Unify.prepare(sources, options: options).plan.tiny
        target = directory.appending(path: "Reel.mp4")
        sentinel = directory.appending(path: "Reel-1.mp4")
        try Data("someone else's file".utf8).write(to: sentinel)
    }

    var leftovers: [String] {
        stagingFolders(in: directory).flatMap { folder in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return [folder.lastPathComponent] + names.map { "\(folder.lastPathComponent)/\($0)" }
        }
    }

    func sentinelIntact() -> Bool {
        (try? Data(contentsOf: sentinel)) == Data("someone else's file".utf8)
    }

    func export(replacing authorized: UnifyFileIdentity? = nil,
                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> UnifyExportOutcome {
        try await Unify.export(sources: sources, plan: plan, options: options, to: target, authorized: authorized) {
            progress($0)
        }
    }
}

private func isMovie(_ url: URL) async -> Bool {
    let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)
    return tracks?.isEmpty == false
}

/// Cancels the task that is running the export from inside its own progress callback.
private func cancelCurrentTask() { withUnsafeCurrentTask { $0?.cancel() } }

private func reason(_ code: Int32) -> String { String(cString: strerror(code)) }

// MARK: Destinations

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyExportToANewPathIsExclusiveAndNeverTouchesSiblings() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    // The movie is staged in one owner-only folder. Another program's file that turns up there survives cleanup.
    let (directory, target) = (fixture.directory, fixture.target)
    let seen = Log()
    let outcome = try await fixture.export { fraction in
        guard fraction < 1, seen.claim() else { return }
        for folder in stagingFolders(in: directory) {
            seen.modes.append(mode(of: folder))
            try? Data("stranger".utf8).write(to: folder.appending(path: "Remaker-ABC123"))
        }
    }
    #expect(outcome.result.url == target && !outcome.replaced && outcome.redirected == nil)
    #expect(await isMovie(target))
    #expect(seen.modes == [0o700])
    let kept = stagingFolders(in: directory)
    #expect(kept.count == 1 && fixture.leftovers.last?.hasSuffix("/Remaker-ABC123") == true && fixture.leftovers.count == 2)
    for folder in kept { try FileManager.default.removeItem(at: folder) }
    #expect(fixture.sentinelIntact())

    // A file that is at the "new" destination, or appears there while the movie is encoded, is never overwritten.
    let other = Data("Competing export".utf8)
    for early in [true, false] {
        try FileManager.default.removeItem(at: target)
        if early { try other.write(to: target) }
        let collision = try await #require(throws: UnifyPublicationFailure.self) {
            try await fixture.export { _ in try? other.write(to: target, options: .withoutOverwriting) }
        }
        #expect(collision.errnoCode == EEXIST && collision.url == target)
        #expect(UnifyInterruption.classify(collision, cancelRequested: true) == .failed(collision.localizedDescription))
        #expect(try Data(contentsOf: target) == other)
        #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
    }
}

private enum Swapped: CaseIterable { case never, beforeRendering, whileRendering }

/// Permission to replace covers the file that was there when the user gave it, and no newer one.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: Swapped.allCases)
private func unifyReplacesOnlyTheFileItWasGivenAndReportsCompletionOncePublished(swapped: Swapped) async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let (directory, target) = (fixture.directory, fixture.target)
    let authorized = try plant("old movie", at: target)
    if swapped == .beforeRendering { try plant("newer file", at: target) }
    let log = Log()
    let outcome = try await fixture.export(replacing: authorized) { fraction in
        log.append(fraction, published: UnifyFileIdentity.regularFile(at: target) != authorized)
        guard log.claim() else { return }
        for outer in stagingFolders(in: directory) {
            log.modes.append(mode(of: outer))
            for inner in stagingFolders(in: outer) { log.modes.append(mode(of: inner)) }
        }
        if swapped == .whileRendering { _ = try? plant("newer file", at: target) }
    }
    #expect(outcome.requested == target)
    #expect(await isMovie(outcome.result.url))
    // An owner-only folder holds the render's own owner-only folder.
    #expect(log.modes == [0o700, 0o700])
    // The X-1 sibling is someone else's file: it is neither used for staging nor deleted.
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
    guard swapped == .never else {
        #expect(!outcome.replaced && outcome.isRedirected && outcome.result.url.lastPathComponent == "Reel-2.mp4")
        #expect(try Data(contentsOf: target) == Data("newer file".utf8))
        return
    }
    #expect(outcome.replaced && !outcome.isRedirected && outcome.result.url == target)
    // Every report before the last is below 1 and made while the old file was still in place; the single 1
    // comes after the movie was swapped in and verified.
    let entries = log.entries
    #expect(entries.count > 1 && entries.last?.fraction == 1 && entries.last?.published == true)
    #expect(entries.dropLast().allSatisfy { $0.fraction < 1 && !$0.published })
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyReplacementNeverReplacesAnInputOrTheSoundtrack() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let input = fixture.sources[0].url
    let before = try Data(contentsOf: input)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: input))
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: input, authorized: authorized)
    }
    // Through a symbolic link to the input as well.
    let link = fixture.directory.appending(path: "alias.mp4")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)
    let linked = try #require(UnifyFileIdentity.resolved(link))
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: link, authorized: linked)
    }
    #expect(try Data(contentsOf: input) == before)

    // Through a hard link, which shares the input's identity under another name and extension.
    let hardLink = fixture.directory.appending(path: "hard-alias.mp4")
    try FileManager.default.linkItem(at: input, to: hardLink)
    let inputIdentity = try #require(UnifyFileIdentity.regularFile(at: input))
    let hardLinked = try #require(UnifyFileIdentity.regularFile(at: hardLink))
    #expect(hardLinked == inputIdentity)
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: hardLink, authorized: hardLinked)
    }
    #expect(try Data(contentsOf: input) == before && UnifyFileIdentity.regularFile(at: input) == inputIdentity)
    #expect(try Data(contentsOf: hardLink) == before && UnifyFileIdentity.regularFile(at: hardLink) == inputIdentity)

    let music = fixture.directory.appending(path: "music.wav")
    try writeWAV(music, seconds: 1) { _ in 0 }
    var scored = fixture.options
    scored.audio.soundtrack = music
    let soundtrack = try #require(UnifyFileIdentity.regularFile(at: music))
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: scored,
                               to: music, authorized: soundtrack)
    }
    #expect(FileManager.default.fileExists(atPath: music.path) && fixture.leftovers.isEmpty)
}

// MARK: Cancellation

/// Cancelling in time leaves the old file, or nothing. Once the movie is published it is too late to undo it, so
/// that is a success.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: [true, false], [false, true])
func unifyCancelledExportLeavesNoTraceUnlessItWasAlreadyPublished(replacing: Bool, late: Bool) async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let target = fixture.target
    let authorized = replacing ? try plant("old movie", at: target) : nil
    let job = Task {
        try await fixture.export(replacing: authorized) { fraction in
            if (fraction >= 1) == late { cancelCurrentTask() }
        }
    }
    if late {
        let outcome = try await job.value
        #expect(job.isCancelled && outcome.replaced == replacing && outcome.result.url == target)
        #expect(await isMovie(target))
    } else {
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect((try? Data(contentsOf: target)) == (replacing ? Data("old movie".utf8) : nil))
    }
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

/// What an export's progress callbacks observed, one callback at a time.
private final class Log: @unchecked Sendable {
    struct Entry {
        let fraction: Double
        let published: Bool
    }

    private let lock = NSLock()
    private var recorded: [Entry] = []
    private var observed: [mode_t?] = []
    private var claimed = false

    var entries: [Entry] { lock.withLock { recorded } }
    var modes: [mode_t?] {
        get { lock.withLock { observed } }
        set { lock.withLock { observed = newValue } }
    }

    func append(_ fraction: Double, published: Bool) {
        lock.withLock { recorded.append(Entry(fraction: fraction, published: published)) }
    }

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

private func stagingFolders(in directory: URL) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        .filter { $0.hasPrefix(".lutty") }
        .map { directory.appending(path: $0, directoryHint: .isDirectory) }
}

private func mode(of url: URL) -> mode_t? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return info.st_mode & 0o777
}

// MARK: Publication races and faults
// Deterministic injection at each rename and destination check a publication makes, on tiny byte files:
// every sentinel, displaced item and published movie is checked by identity and bytes.

private let movieBytes = Data("rendered movie".utf8)
private let swapFlag = UInt32(RENAME_SWAP)
private let exclusiveFlag = UInt32(RENAME_EXCL)

/// Put a new file at `url` the way another process would, replacing whatever was there.
@discardableResult
private func plant(_ text: String, at url: URL) throws -> UnifyFileIdentity {
    try? FileManager.default.removeItem(at: url)
    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    return try #require(UnifyFileIdentity.regularFile(at: url))
}

/// A destination folder with an existing movie, a sibling owned by someone else and a staged, adopted movie.
private struct Stage: @unchecked Sendable {
    let directory: URL
    let target: URL
    let sentinel: URL
    let staging: UnifyStaging
    let movie: UnifyFileIdentity
    let authorized: UnifyFileIdentity

    init(bytes: Data = movieBytes) throws {
        directory = try scratchFolder()
        target = directory.appending(path: "Reel.mp4")
        sentinel = directory.appending(path: "Reel-1.mp4")
        try Data("someone else's file".utf8).write(to: sentinel)
        authorized = try plant("old movie", at: target)
        staging = try UnifyStaging(beside: target)
        try bytes.write(to: staging.movie)
        movie = try #require(UnifyFileIdentity.regularFile(at: staging.movie))
        try staging.adoptMovie(movie)
    }

    var sibling: URL { directory.appending(path: "Reel-2.mp4") }
    func named(_ name: String) -> URL { directory.appending(path: name) }

    var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] }
    var hidden: [String] { names.filter { $0.hasPrefix(".lutty") } }
    var recoveries: [String] { names.filter { $0.hasPrefix("Lutty Recovery") } }

    func sentinelIntact() -> Bool {
        (try? Data(contentsOf: sentinel)) == Data("someone else's file".utf8)
    }

    /// The text of every file in the folder by name, with "<link>" and "<folder>" for the rest.
    var contents: [String: String] {
        Dictionary(uniqueKeysWithValues: names.map { name in
            let url = named(name)
            if UnifyFileIdentity.regularFile(at: url) != nil {
                return (name, String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self))
            }
            var info = stat()
            lstat(url.path, &info)
            return (name, info.st_mode & S_IFMT == S_IFLNK ? "<link>" : "<folder>")
        })
    }

    func holds(_ url: URL, _ bytes: Data, _ identity: UnifyFileIdentity?) -> Bool {
        identity != nil && (try? Data(contentsOf: url)) == bytes && UnifyFileIdentity.regularFile(at: url) == identity
    }

    func exists(_ url: URL) -> Bool { UnifyFileIdentity.item(at: url) != nil }

    func publish(_ script: RenameScript) throws -> UnifyPublication {
        try Unify.publish(staging, replacing: target, authorized: authorized, using: script.fileSystem)
    }
}

/// Runs each rename through `step`, which can change files before or after calling the real rename, or
/// return an error instead of calling it. `lookup` can replace the destination check.
private final class RenameScript: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UInt32] = []
    private let step: (Int, UInt32, () -> Int32) -> Int32
    private let lookup: (@Sendable (URL) -> UnifyPathState)?
    private let copy: (@Sendable (URL, UnifyFileIdentity, URL) -> Result<UnifyFileIdentity, UnifyErrno>)?

    /// `step` is required so a trailing closure always binds to it, never to `lookup` or `copy`.
    init(lookup: (@Sendable (URL) -> UnifyPathState)? = nil,
         copy: (@Sendable (URL, UnifyFileIdentity, URL) -> Result<UnifyFileIdentity, UnifyErrno>)? = nil,
         _ step: @escaping (Int, UInt32, () -> Int32) -> Int32) {
        self.lookup = lookup
        self.copy = copy
        self.step = step
    }

    convenience init(lookup: (@Sendable (URL) -> UnifyPathState)? = nil) {
        self.init(lookup: lookup, copy: nil) { _, _, live in live() }
    }

    var flags: [UInt32] { lock.withLock { recorded } }

    var fileSystem: UnifyFileSystem {
        UnifyFileSystem(rename: { from, to, flags in
            let index = self.lock.withLock {
                self.recorded.append(flags)
                return self.recorded.count - 1
            }
            return self.step(index, flags) { UnifyFileSystem.live.rename(from, to, flags) }
        }, lookup: lookup ?? { UnifyPathState.at($0) },
        copy: copy ?? { UnifyFileSystem.copyExclusively($0, expected: $1, to: $2) })
    }
}

private enum SwapRace: CaseIterable {
    /// Another file takes the name between the identity check and the swap.
    case fileTakesTheName
    /// The same, and yet another replaces the movie right after the swap.
    case fileTakesTheNameTwice
    /// The movie is replaced right after the swap, before it is checked.
    case movieIsReplaced
    /// The file the swap moved out of the way disappears, or something else takes its place.
    case oldFileVanishes, oldFileIsSwitched
}

/// Nothing a swap displaces is deleted unless both sides are confirmed; the user is told where it is, even when the
/// export was cancelled meanwhile.
@Test(.fastTest, .timeLimit(.minutes(1)), arguments: SwapRace.allCases, [false, true])
private func unifyPublicationPreservesWhatRacedTheSwap(race: SwapRace, cancelled: Bool) async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let aside = stage.named("aside")
    let sentinel = UnifyFileIdentity.regularFile(at: stage.sentinel)
    let script = RenameScript { index, _, live in
        guard index == 0 else { return live() }
        if race == .fileTakesTheName || race == .fileTakesTheNameTwice {
            try? FileManager.default.moveItem(at: stage.target, to: aside)
            _ = try? plant("intruder", at: stage.target)
        }
        let code = live()
        switch race {
        case .fileTakesTheName: break
        case .fileTakesTheNameTwice, .movieIsReplaced: _ = try? plant("third", at: stage.target)
        case .oldFileVanishes: unlink(stage.staging.movie.path)
        case .oldFileIsSwitched:
            try? FileManager.default.moveItem(at: stage.staging.movie, to: aside)
            _ = try? plant("different", at: stage.staging.movie)
        }
        if cancelled { cancelCurrentTask() }
        return code
    }
    let job = Task { try stage.publish(script) }
    let recovery = try await #require(throws: UnifyPublicationRecovery.self) { try await job.value }
    stage.staging.finish()

    // One swap and no second attempt, which could move a stranger's file into the requested name.
    #expect(script.flags == [swapFlag])
    let folder = recovery.folder.lastPathComponent
    var expected = ["Reel-1.mp4": "someone else's file", folder: "<folder>"]
    let recovered: String?
    switch race {
    case .fileTakesTheName:
        (expected["Reel.mp4"], expected["aside"], recovered) = ("rendered movie", "old movie", "intruder")
    case .fileTakesTheNameTwice:
        (expected["Reel.mp4"], expected["aside"], recovered) = ("third", "old movie", "intruder")
    case .movieIsReplaced:
        (expected["Reel.mp4"], recovered) = ("third", "old movie")
    case .oldFileVanishes:
        (expected["Reel.mp4"], recovered) = ("rendered movie", nil)
    case .oldFileIsSwitched:
        (expected["Reel.mp4"], expected["aside"], recovered) = ("rendered movie", "old movie", "different")
    }
    #expect(stage.contents == expected)
    #expect(stage.recoveries == [folder])
    let kept = recovery.folder.appending(path: "movie.mp4")
    #expect((try? Data(contentsOf: kept)) == recovered.map { Data($0.utf8) })
    #expect(UnifyFileIdentity.regularFile(at: stage.sentinel) == sentinel)
    if expected["Reel.mp4"] == "rendered movie" { #expect(stage.holds(stage.target, movieBytes, stage.movie)) }
    if expected["aside"] != nil { #expect(UnifyFileIdentity.regularFile(at: aside) == stage.authorized) }
    if race == .movieIsReplaced { #expect(UnifyFileIdentity.regularFile(at: kept) == stage.authorized) }

    #expect(recovery.destination == stage.target && recovery.displaced)
    #expect(recovery.kept == (race == .movieIsReplaced))
    let message = recovery.localizedDescription
    #expect(message.contains(recovery.folder.path))
    #expect(message.contains("is kept as movie.mp4") == (race == .movieIsReplaced))
    #expect(message.contains("Inspect the destination and the recovery location") == (race != .movieIsReplaced))
    #expect(job.isCancelled == cancelled)
    #expect(UnifyInterruption.classify(recovery, cancelRequested: cancelled, destination: stage.target)
        == .needsAttention(message, url: recovery.folder))
}

/// How a name turned out to be taken or unusable, and where the movie went instead.
private struct NameCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var before: @Sendable (Stage) throws -> Void = { _ in }
    var lookup: (@Sendable (URL) -> UnifyPathState)?
    /// Runs at each rename; returns an error code to fail it, or nil to let it happen.
    var during: @Sendable (Stage, _ index: Int, _ flag: UInt32) -> Int32? = { _, _, _ in nil }
    let flags: [UInt32]
    var name = "Reel-2.mp4"
    var because: String? = "Reel.mp4 changed after it was chosen for replacement"
    /// The files left besides the movie and the sibling that was there all along.
    let others: [String: String]

    static let all: [NameCase] = [
        NameCase(testDescription: "a newer file", before: { try plant("newer", at: $0.target) },
                 flags: [exclusiveFlag], others: ["Reel.mp4": "newer"]),
        NameCase(testDescription: "a folder", before: {
            try FileManager.default.removeItem(at: $0.target)
            try FileManager.default.createDirectory(at: $0.target, withIntermediateDirectories: false)
        }, flags: [exclusiveFlag], others: ["Reel.mp4": "<folder>"]),
        NameCase(testDescription: "a link to a sibling", before: {
            try FileManager.default.removeItem(at: $0.target)
            try FileManager.default.createSymbolicLink(at: $0.target, withDestinationURL: $0.sentinel)
        }, flags: [exclusiveFlag], others: ["Reel.mp4": "<link>"]),
        // A failed check is never read as "nothing there".
        NameCase(testDescription: "a name that can't be checked",
                 lookup: { $0.lastPathComponent == "Reel.mp4" ? .unreadable(EACCES) : UnifyPathState.at($0) },
                 flags: [exclusiveFlag], because: "Reel.mp4 could not be checked (\(reason(EACCES)))",
                 others: ["Reel.mp4": "old movie"]),
        NameCase(testDescription: "names taken on disk, by a racing writer, and reported as taken",
                 before: { try plant("newer", at: $0.target) }, during: { stage, index, _ in
                     if index == 0 { _ = try? plant("racer", at: stage.sibling) }
                     return index == 1 ? EEXIST : nil
                 }, flags: [exclusiveFlag, exclusiveFlag, exclusiveFlag], name: "Reel-4.mp4",
                 others: ["Reel.mp4": "newer", "Reel-2.mp4": "racer"]),
        NameCase(testDescription: "the old file vanished", during: { stage, index, _ in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            return nil
        }, flags: [swapFlag, exclusiveFlag], name: "Reel.mp4", because: nil, others: [:]),
        NameCase(testDescription: "the old file vanished and a newcomer took its name", during: { stage, index, _ in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            if index == 1 { _ = try? plant("newcomer", at: stage.target) }
            return nil
        }, flags: [swapFlag, exclusiveFlag, exclusiveFlag], others: ["Reel.mp4": "newcomer"]),
    ] + [ENOTSUP, EINVAL].map { (code: Int32) in
        // Never a plain, overwriting rename.
        NameCase(testDescription: "a disk that can't swap (\(code))", during: { _, _, flag in flag == swapFlag ? code : nil },
                 flags: [swapFlag, exclusiveFlag], because: "this volume cannot replace Reel.mp4 atomically",
                 others: ["Reel.mp4": "old movie"])
    }
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: NameCase.all)
private func unifyPublicationTakesAFreeNameInsteadOfAnotherFiles(_ entry: NameCase) throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    try entry.before(stage)
    let target = UnifyFileIdentity.item(at: stage.target)
    let script = RenameScript(lookup: entry.lookup) { index, flag, live in entry.during(stage, index, flag) ?? live() }
    #expect(try stage.publish(script) == UnifyPublication(
        url: stage.named(entry.name), replaced: false,
        redirected: entry.because.map { "Saved as \(entry.name) because \($0)." }))
    #expect(script.flags == entry.flags)
    stage.staging.finish()
    #expect(stage.contents == entry.others.merging(
        ["Reel-1.mp4": "someone else's file", entry.name: "rendered movie"], uniquingKeysWith: { $1 }))
    #expect(stage.holds(stage.named(entry.name), movieBytes, stage.movie))
    if !entry.flags.contains(swapFlag) { #expect(UnifyFileIdentity.item(at: stage.target) == target) }
}

/// Why a publication gave up, and what it says about it.
private struct FailureCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var before: @Sendable (Stage) throws -> Void = { _ in }
    let during: @Sendable (Stage, _ index: Int, _ flag: UInt32, _ live: () -> Int32) -> Int32
    let flags: [UInt32]
    /// The whole message, or the part that matters.
    let message: String
    /// The name to look at, because something may be there.
    var unconfirmed: String?
    let left: [String: String]

    static let all: [FailureCase] = [
        FailureCase(testDescription: "every name is taken", before: { try plant("newer", at: $0.target) },
                    during: { _, _, _, _ in EEXIST }, flags: Array(repeating: exclusiveFlag, count: 8),
                    message: "Could not find a free name beside Reel.mp4", left: ["Reel.mp4": "newer"]),
        FailureCase(testDescription: "not allowed", before: { try plant("newer", at: $0.target) },
                    during: { _, _, _, _ in EACCES }, flags: [exclusiveFlag], message: reason(EACCES),
                    left: ["Reel.mp4": "newer"]),
        FailureCase(testDescription: "the disk fails at the requested name, now free",
                    before: { try FileManager.default.removeItem(at: $0.target) },
                    during: { _, _, flag, _ in flag == exclusiveFlag ? EIO : ENOTSUP }, flags: [exclusiveFlag],
                    message: "Could not save Reel.mp4: \(reason(EIO)). Lutty did not leave a file at ", left: [:]),
        FailureCase(testDescription: "the disk fails at the next name",
                    during: { _, _, flag, _ in flag == swapFlag ? ENOTSUP : EIO }, flags: [swapFlag, exclusiveFlag],
                    message: "Could not save the video as Reel-2.mp4 beside Reel.mp4 after this volume cannot replace "
                        + "Reel.mp4 atomically: \(reason(EIO)). Lutty did not leave a file at ",
                    left: ["Reel.mp4": "old movie"]),
        FailureCase(testDescription: "the disk is full",
                    during: { _, _, flag, _ in flag == swapFlag ? ENOTSUP : ENOSPC }, flags: [swapFlag, exclusiveFlag],
                    message: reason(ENOSPC), left: ["Reel.mp4": "old movie"]),
        // Another file replaces the movie as soon as it is in place.
        FailureCase(testDescription: "the movie is replaced at the requested name", during: { stage, index, _, live in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            let code = live()
            if index == 1 { _ = try? plant("late", at: stage.target) }
            return code
        }, flags: [swapFlag, exclusiveFlag], message: "Reel.mp4", unconfirmed: "Reel.mp4", left: ["Reel.mp4": "late"]),
        FailureCase(testDescription: "the movie is replaced at the next name", before: { try plant("newer", at: $0.target) },
                    during: { stage, _, _, live in
                        let code = live()
                        _ = try? plant("late", at: stage.sibling)
                        return code
                    }, flags: [exclusiveFlag], message: "Reel-2.mp4", unconfirmed: "Reel-2.mp4",
                    left: ["Reel.mp4": "newer", "Reel-2.mp4": "late"]),
    ]
}

/// A failure keeps its own reason even when the user has also cancelled, so nobody takes it for a clean cancel.
@Test(.fastTest, .timeLimit(.minutes(1)), arguments: FailureCase.all)
private func unifyPublicationThatFailsSaysWhyAndTouchesNothing(_ entry: FailureCase) async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    try entry.before(stage)
    let script = RenameScript { index, flag, live in entry.during(stage, index, flag, live) }
    let job = Task.detached {
        cancelCurrentTask()
        return try stage.publish(script)
    }
    let error = try await #require(throws: (any Error).self) { try await job.value }
    stage.staging.finish()
    #expect(script.flags == entry.flags)
    #expect(stage.contents == entry.left.merging(["Reel-1.mp4": "someone else's file"], uniquingKeysWith: { $1 }))

    let message = error.localizedDescription
    #expect(message.contains(entry.message), "\(message)")
    let outcome = ExportJobOutcome.interrupted(by: error, cancelRequested: true, destination: stage.target)
    #expect(outcome.state == .failed)
    if let name = entry.unconfirmed {
        #expect((error as? UnifyUnconfirmedPublication)?.url == stage.named(name))
        #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: stage.target)
            == .needsAttention(message, url: stage.named(name)))
    } else {
        let failure = try #require(error as? UnifyPublicationFailure)
        #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: stage.target) == .failed(message))
        #expect(!message.contains("may remain") && outcome.remaining == nil)
        #expect(ExportFailure.isDiskFull(error) == (failure.errnoCode == ENOSPC))
        // The same reason, wrapped by the system in a render that fails earlier, is kept too.
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(failure.errnoCode)),
        ])
        #expect(UnifyInterruption.classify(wrapped, cancelRequested: true, destination: stage.target)
            == .failed(failure.errnoCode == ENOSPC ? "Could not write to \(stage.target.path): \(reason(ENOSPC))"
                : "Could not save Reel.mp4: \(reason(failure.errnoCode))."))
    }
}

/// Like ExFAT: neither atomic swap nor exclusive rename. The movie is copied into a newly created file under a
/// new name; nothing is replaced and cleanup removes the staged original.
@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [ENOTSUP, EXDEV])
func unifyPublicationCopiesExclusivelyWhereExclusiveRenameIsUnsupported(code: Int32) throws {
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript { _, _, _ in code }
        #expect(try stage.publish(script) == UnifyPublication(
            url: stage.sibling, replaced: false,
            redirected: "Saved as Reel-2.mp4 because this volume cannot replace Reel.mp4 atomically."))
        #expect(script.flags == [swapFlag, exclusiveFlag])
        #expect(UnifyFileIdentity.regularFile(at: stage.sibling) != stage.movie)
        #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
        #expect(stage.holds(stage.staging.movie, movieBytes, stage.movie))
        stage.staging.finish()
        #expect(stage.contents == ["Reel-1.mp4": "someone else's file", "Reel.mp4": "old movie", "Reel-2.mp4": "rendered movie"])
    }
    // A name taken before the copy is skipped, never overwritten.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript { index, _, _ in
            if index == 1 { _ = try? plant("racer", at: stage.sibling) }
            return code
        }
        #expect(try stage.publish(script).url == stage.named("Reel-3.mp4"))
        #expect(script.flags == [swapFlag, exclusiveFlag, exclusiveFlag])
        stage.staging.finish()
        #expect(stage.contents == ["Reel-1.mp4": "someone else's file", "Reel.mp4": "old movie", "Reel-2.mp4": "racer",
                                   "Reel-3.mp4": "rendered movie"])
    }
    // An authorized file that vanished is recreated by the copy at the requested name.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript { index, _, _ in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            return code
        }
        #expect(try stage.publish(script) == UnifyPublication(url: stage.target, replaced: false))
        stage.staging.finish()
        #expect(stage.contents == ["Reel-1.mp4": "someone else's file", "Reel.mp4": "rendered movie"])
    }
    // A failed copy stops with its reason and leaves nothing published.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript(copy: { _, _, _ in .failure(UnifyErrno(EIO)) }) { _, _, _ in code }
        let error = try #require(throws: UnifyPublicationFailure.self) { try stage.publish(script) }
        #expect(error.url == stage.sibling && error.errnoCode == EIO && error.localizedDescription.contains(reason(EIO)))
        stage.staging.finish()
        #expect(stage.contents == ["Reel-1.mp4": "someone else's file", "Reel.mp4": "old movie"])
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyIsCompleteOrLeavesNothing() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let (source, movie) = (stage.staging.movie, stage.movie)
    // It replaces nothing, and copies only the movie it was given.
    #expect(UnifyFileSystem.copyExclusively(source, expected: movie, to: stage.target) == .failure(UnifyErrno(EEXIST)))
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
    #expect(UnifyFileSystem.copyExclusively(source, expected: stage.authorized, to: stage.sibling)
        == .failure(UnifyErrno(ESTALE)))
    #expect(!stage.exists(stage.sibling))
    // Cancelled before it starts.
    let cancelled = await Task.detached {
        cancelCurrentTask()
        return UnifyFileSystem.copyExclusively(source, expected: movie, to: stage.sibling)
    }.value
    let cancellation = try #require(throws: UnifyErrno.self) { try cancelled.get() }
    #expect(throws: CancellationError.self) { try cancellation.checkPublication() }
    #expect(cancellation.code == ECANCELED && !stage.exists(stage.sibling))

    // Interrupted and short writes are carried on to the end.
    var (writes, flushes) = (0, 0)
    let io = UnifyFileSystem.CopyIO(write: { fd, bytes, count in
        writes += 1
        if writes == 1 {
            errno = EINTR
            return -1
        }
        return Darwin.write(fd, bytes, min(3, count))
    }, sync: { fd in
        flushes += 1
        if flushes == 1 {
            errno = EINTR
            return -1
        }
        return fsync(fd)
    })
    let copy = try UnifyFileSystem.copyExclusively(source, expected: movie, to: stage.sibling, io: io).get()
    #expect(writes > 2 && flushes == 2)
    #expect(copy != movie && stage.holds(stage.sibling, movieBytes, copy) && stage.holds(source, movieBytes, movie))
}

private enum CopyFault: CaseIterable { case cancelled, cancelledAndMoved, flushFails, closeFails, nothingWritten }

/// Once the copy has made a file, stopping for any reason names that file; it is never called a success or a clean cancel.
@Test(.fastTest, .timeLimit(.minutes(1)), arguments: CopyFault.allCases)
private func unifyExclusiveCopyNamesThePartialFileItLeaves(fault: CopyFault) async throws {
    let chunk = 1024 * 1024
    let bytes = Data(repeating: 0x4C, count: chunk + 16)
    let stage = try Stage(bytes: bytes)
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let moved = stage.named("moved-partial.mp4")
    let job = Task.detached {
        let script = RenameScript(copy: { source, movie, url in
            var io = UnifyFileSystem.CopyIO()
            func fail() -> Int32 {
                cancelCurrentTask()
                errno = EIO
                return -1
            }
            switch fault {
            case .cancelled, .cancelledAndMoved:
                io.write = { fd, buffer, count in
                    #expect(count == chunk)
                    let written = Darwin.write(fd, buffer, count)
                    if fault == .cancelledAndMoved {
                        try? FileManager.default.moveItem(at: url, to: moved)
                        _ = try? plant("late occupant", at: url)
                    }
                    cancelCurrentTask()
                    return written
                }
            case .flushFails: io.sync = { _ in fail() }
            case .closeFails:
                io.close = { fd in
                    Darwin.close(fd)
                    return fail()
                }
            case .nothingWritten: io.write = { _, _, _ in 0 }
            }
            return UnifyFileSystem.copyExclusively(source, expected: movie, to: url, io: io)
        }) { _, _, _ in ENOTSUP }
        return try stage.publish(script)
    }
    let error = try await #require(throws: UnifyPartialPublication.self) { try await job.value }
    let message = error.localizedDescription
    #expect(error.url == stage.sibling && message.contains(stage.sibling.path))
    #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: stage.target)
        == .needsAttention(message, url: stage.sibling))
    switch fault {
    case .cancelled:
        #expect(message.contains("cancelled"))
        #expect(try Data(contentsOf: stage.sibling) == bytes.prefix(chunk))
    case .cancelledAndMoved:
        #expect(message.contains("cancelled"))
        #expect(try Data(contentsOf: moved) == bytes.prefix(chunk))
        #expect(try Data(contentsOf: stage.sibling) == Data("late occupant".utf8))
    case .flushFails, .closeFails:
        #expect(message.contains(reason(EIO)))
        #expect(try Data(contentsOf: stage.sibling) == bytes)
    case .nothingWritten:
        #expect(message.contains(reason(EIO)))
        #expect(try Data(contentsOf: stage.sibling).isEmpty)
    }
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.sentinelIntact())
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
}

// MARK: Staging

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStagingPublishesAndDeletesOnlyTheMovieItRendered() throws {
    // The authorized file waits in private staging until cleanup, which removes only it.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        #expect(mode(of: stage.staging.folder) == 0o700)
        let script = RenameScript()
        #expect(try stage.publish(script) == UnifyPublication(url: stage.target, replaced: true))
        #expect(script.flags == [swapFlag])
        #expect(stage.holds(stage.staging.movie, Data("old movie".utf8), stage.authorized))
        stage.staging.finish()
        #expect(stage.holds(stage.target, movieBytes, stage.movie))
        #expect(stage.contents == ["Reel-1.mp4": "someone else's file", "Reel.mp4": "rendered movie"])
    }
    // Something else now sits at the movie's name: it is neither swapped in, published nor deleted.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let stranger = try plant("stranger", at: stage.staging.folder.appending(path: "stranger.mp4"))
        let impostor = try plant("impostor", at: stage.staging.movie)
        let script = RenameScript()
        let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
        #expect(script.flags.isEmpty)
        // Nothing was moved: the wording must not claim that an item was displaced from the destination.
        #expect(!recovery.displaced && recovery.kept)
        #expect(recovery.localizedDescription.contains("Reel.mp4 was not changed"))
        #expect(!recovery.localizedDescription.contains("moved away"))
        #expect(recovery.localizedDescription.contains(recovery.folder.path))
        stage.staging.finish()
        #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
        #expect(stage.holds(recovery.folder.appending(path: "movie.mp4"), Data("impostor".utf8), impostor))
        #expect(stage.holds(recovery.folder.appending(path: "stranger.mp4"), Data("stranger".utf8), stranger))
        #expect(!stage.exists(stage.sibling) && stage.sentinelIntact())
    }
    // Without a publication, cleanup deletes the movie and leaves anything it does not own, files and
    // folders alike, so the staging folder stays.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let leftover = stage.staging.folder.appending(path: "leftover.mp4")
        let leftoverID = try plant("leftover", at: leftover)
        let nested = stage.staging.folder.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let deep = try plant("deep", at: nested.appending(path: "deep.mp4"))
        stage.staging.finish()
        #expect(!stage.exists(stage.staging.movie))
        #expect(stage.holds(leftover, Data("leftover".utf8), leftoverID))
        #expect(stage.holds(nested.appending(path: "deep.mp4"), Data("deep".utf8), deep))
    }
    // The staging folder is moved away and another folder, then a link, takes its path. Neither is published
    // from or cleaned.
    for publishes in [false, true] {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let original = stage.staging.folder
        let moved = stage.named("moved")
        try FileManager.default.moveItem(at: original, to: moved)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let lookalike = try plant("lookalike", at: stage.staging.movie)
        if publishes {
            let error = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(RenameScript()) }
            #expect(!error.displaced && !error.kept && error.localizedDescription.contains("was last at"))
        }
        stage.staging.finish()
        #expect(stage.holds(stage.staging.movie, Data("lookalike".utf8), lookalike))
        #expect(stage.holds(moved.appending(path: "movie.mp4"), movieBytes, stage.movie))
        #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
        guard !publishes else { continue }

        try FileManager.default.removeItem(at: original)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: moved)
        stage.staging.finish()
        #expect(UnifyFileIdentity.item(at: original) != nil && UnifyFileIdentity.regularFile(at: original) == nil)
        #expect(stage.holds(moved.appending(path: "movie.mp4"), movieBytes, stage.movie))
    }
}
