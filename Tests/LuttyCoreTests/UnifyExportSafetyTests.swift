@preconcurrency import AVFoundation
import CoreImage
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

// Destination safety and soundtrack validation for Unify exports: exclusive new paths, identity-checked
// replacement through private staging, protected inputs, cancellation cleanup and plan/run agreement.

private func folder() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyUnifySafety-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private func png(_ url: URL, gray: Double) throws {
    let context = try #require(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(colorSpace: GradeEngine.sRGB, components: [gray, gray, gray, 1])!)
    context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
}

private func silentWAV(_ url: URL, seconds: Double) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let frames = AVAudioFrameCount((seconds * 48_000).rounded())
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

private func safetyOptions(_ style: UnifyStyle = .slideshow) -> UnifyOptions {
    var options = UnifyOptions(style: style)
    options.draft = true
    options.canvas = .square1080
    options.framing = .fill
    options.photoSeconds = 1
    return options
}

private struct Fixture {
    let directory: URL
    let sources: [UnifySource]
    let options: UnifyOptions
    let plan: UnifyPlan
    let target: URL
    let sentinel: URL

    init() async throws {
        directory = try folder()
        var sources: [UnifySource] = []
        for index in 0..<2 {
            let url = directory.appending(path: "photo\(index).png")
            try png(url, gray: 0.3 + 0.3 * Double(index))
            sources.append(UnifySource(url: url))
        }
        self.sources = sources
        options = safetyOptions()
        plan = try await Unify.prepare(sources, options: options).plan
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
}

private func isMovie(_ url: URL) async -> Bool {
    let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)
    return tracks?.isEmpty == false
}

/// Cancels the task that is running the export from inside its own progress callback.
private func cancelCurrentTask() { withUnsafeCurrentTask { $0?.cancel() } }

// MARK: Destinations

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyExportToANewPathIsExclusiveAndNeverTouchesSiblings() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let outcome = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                         to: fixture.target, authorized: nil)
    #expect(outcome.result.url == fixture.target && !outcome.replaced && outcome.redirected == nil)
    #expect(await isMovie(fixture.target))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)

    // A file that appears at a "new" destination is never overwritten.
    let collision = try await #require(throws: UnifyPublicationFailure.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: fixture.target, authorized: nil)
    }
    #expect(collision.errnoCode == EEXIST && collision.url == fixture.target)
    #expect(UnifyInterruption.classify(collision, cancelRequested: true) == .failed(collision.localizedDescription))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyReplacementUsesPrivateStagingAndOnlyReplacesTheAuthorizedFile() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    let outcome = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                         to: fixture.target, authorized: authorized)
    #expect(outcome.replaced && outcome.redirected == nil && outcome.result.url == fixture.target)
    #expect(outcome.requested == fixture.target && !outcome.isRedirected)
    #expect(await isMovie(fixture.target))
    #expect(UnifyFileIdentity.regularFile(at: fixture.target) != authorized)
    // The X-1 sibling is someone else's file: it is neither used for staging nor deleted.
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyReplacementOfAFileReplacedBeforeRenderingSavesUnderANewName() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    try FileManager.default.removeItem(at: fixture.target)
    try Data("newer file".utf8).write(to: fixture.target)
    // The authorization was for the old file: the newer one is kept and the movie gets a fresh name,
    // as the replacement prompt says.
    let outcome = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                         to: fixture.target, authorized: authorized)
    #expect(!outcome.replaced && outcome.isRedirected && outcome.result.url.lastPathComponent == "Reel-2.mp4")
    #expect(await isMovie(outcome.result.url))
    #expect(try Data(contentsOf: fixture.target) == Data("newer file".utf8))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyReplacementRedirectsToAFreshNameWhenTheFileChangesWhileRendering() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    let target = fixture.target
    let swapped = Box()
    let outcome = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                         to: target, authorized: authorized) { _ in
        guard swapped.claim() else { return }
        try? FileManager.default.removeItem(at: target)
        try? Data("intruder".utf8).write(to: target)
    }
    #expect(!outcome.replaced && outcome.redirected != nil && outcome.isRedirected)
    #expect(outcome.requested == target && outcome.result.url.lastPathComponent == "Reel-2.mp4")
    #expect(await isMovie(outcome.result.url))
    #expect(try Data(contentsOf: target) == Data("intruder".utf8))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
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
    try silentWAV(music, seconds: 2)
    var scored = fixture.options
    scored.audio.soundtrack = music
    let soundtrack = try #require(UnifyFileIdentity.regularFile(at: music))
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: scored,
                               to: music, authorized: soundtrack)
    }
    #expect(FileManager.default.fileExists(atPath: music.path) && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyReplacementReportsCompletionOnlyOncePublished() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    let target = fixture.target
    let log = Log()
    let outcome = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                         to: target, authorized: authorized) { fraction in
        log.append(fraction, published: UnifyFileIdentity.regularFile(at: target) != authorized)
    }
    #expect(outcome.replaced && outcome.result.url == target)
    // Every report before the last is below 1 and made while the old file was still in place; the single 1
    // comes after the movie was swapped in and verified.
    let entries = log.entries
    #expect(entries.last?.fraction == 1 && entries.last?.published == true)
    #expect(entries.dropLast().allSatisfy { $0.fraction < 1 && !$0.published })
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyStagingFoldersAreOwnerOnlyAndNeverRemovedRecursively() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let (sources, plan, options, target, directory) = (fixture.sources, fixture.plan, fixture.options, fixture.target,
                                                        fixture.directory)
    // A new-path render stages in one owner-only folder. An unrelated file with a writer-style name
    // planted after AVFoundation has started must survive cleanup.
    let seen = Log()
    _ = try await Unify.export(sources: sources, plan: plan, options: options, to: target, authorized: nil) { fraction in
        guard fraction < 1, seen.claim() else { return }
        for folder in stagingFolders(in: directory) {
            seen.modes.append(mode(of: folder))
            try? Data("stranger".utf8).write(to: folder.appending(path: "Remaker-ABC123"))
        }
    }
    #expect(seen.modes.count == 1 && seen.modes.allSatisfy { $0 == 0o700 })
    #expect(await isMovie(target))
    let kept = stagingFolders(in: directory)
    #expect(kept.count == 1)
    #expect(kept.allSatisfy { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) == ["Remaker-ABC123"] })
    for folder in kept { try FileManager.default.removeItem(at: folder) }

    // A replacement stages in an owner-only folder holding the render's own owner-only folder.
    let authorized = try #require(UnifyFileIdentity.regularFile(at: target))
    let nested = Log()
    let outcome = try await Unify.export(sources: sources, plan: plan, options: options, to: target,
                                         authorized: authorized) { fraction in
        guard fraction < 1, nested.claim() else { return }
        for outer in stagingFolders(in: directory) {
            nested.modes.append(mode(of: outer))
            for inner in stagingFolders(in: outer) { nested.modes.append(mode(of: inner)) }
        }
    }
    #expect(outcome.replaced)
    #expect(nested.modes.count == 2 && nested.modes.allSatisfy { $0 == 0o700 })
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

// Run with LUTTY_UNIFY_EXFAT_PROBE set to the root of a disposable mounted ExFAT volume.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)),
      .enabled(if: ProcessInfo.processInfo.environment["LUTTY_UNIFY_EXFAT_PROBE"] != nil))
func unifyExFATPublishesNewAndRedirectsAuthorizedReplacement() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["LUTTY_UNIFY_EXFAT_PROBE"])
    var volume = statfs()
    try #require(statfs(path, &volume) == 0)
    let fileSystem = withUnsafeBytes(of: volume.f_fstypename) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
    try #require(fileSystem == "exfat")
    let output = URL(fileURLWithPath: path, isDirectory: true).appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: output) }
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let target = output.appending(path: "Reel.mp4")
    let taken = output.appending(path: "Reel-1.mp4")
    let occupant = Data("keep the taken sibling".utf8)
    try occupant.write(to: taken)

    let fresh = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                       to: target, authorized: nil)
    #expect(fresh.result.url == target && !fresh.replaced && !fresh.isRedirected)
    #expect(await isMovie(target))
    let original = try Data(contentsOf: target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: target))
    let replacement = try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                                             to: target, authorized: authorized)
    let sibling = output.appending(path: "Reel-2.mp4")
    #expect(replacement.result.url == sibling && !replacement.replaced && replacement.isRedirected)
    #expect(await isMovie(sibling))
    #expect(UnifyFileIdentity.regularFile(at: target) == authorized)
    #expect(try Data(contentsOf: target) == original)
    #expect(try Data(contentsOf: taken) == occupant)

    let expected: Set<String> = ["Reel.mp4", "Reel-1.mp4", "Reel-2.mp4"]
    // Foundation can hide AppleDouble entries, so inspect ExFAT names through readdir.
    let directory = try #require(opendir(output.path))
    defer { closedir(directory) }
    var entries: Set<String> = []
    while let entry = readdir(directory) {
        let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
            String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
        }
        if name != "." && name != ".." { entries.insert(name) }
    }
    #expect(expected.isSubset(of: entries))
    // macOS can attach a provenance AppleDouble to each published file even with a POSIX data copy.
    for name in entries.subtracting(expected) {
        guard name.hasPrefix("._"), expected.contains(String(name.dropFirst(2))) else {
            Issue.record("Unexpected ExFAT entry \(name) in \(entries)")
            continue
        }
        let sidecar = try Data(contentsOf: output.appending(path: name))
        #expect(sidecar.prefix(4).elementsEqual([0, 5, 0x16, 7]))
    }
}

// MARK: Cancellation

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyCancelledReplacementLeavesTheOriginalAndNoStaging() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    let (sources, plan, options, target) = (fixture.sources, fixture.plan, fixture.options, fixture.target)
    let job = Task {
        try await Unify.export(sources: sources, plan: plan, options: options, to: target, authorized: authorized) {
            if $0 < 1 { cancelCurrentTask() }
        }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(try Data(contentsOf: fixture.target) == Data("old movie".utf8))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)

    // A cancelled new-path export leaves nothing at the destination either.
    try FileManager.default.removeItem(at: target)
    let fresh = Task {
        try await Unify.export(sources: sources, plan: plan, options: options, to: target, authorized: nil) {
            if $0 < 1 { cancelCurrentTask() }
        }
    }
    await #expect(throws: CancellationError.self) { try await fresh.value }
    #expect(!FileManager.default.fileExists(atPath: target.path))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifyCancellationPreservesAnotherWritersStagingMovie() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let directory = fixture.directory
    let seen = Log()
    let newcomer = Data("another writer".utf8)
    let job = Task {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: fixture.target, authorized: nil) { fraction in
            guard fraction < 1, seen.claim(), let staging = stagingFolders(in: directory).first else { return }
            let movie = staging.appending(path: "movie.mp4")
            do {
                try FileManager.default.moveItem(at: movie, to: staging.appending(path: "moved.mp4"))
                try newcomer.write(to: movie, options: .withoutOverwriting)
            } catch {
                Issue.record("Could not replace the staged movie during encoding: \(error)")
            }
            cancelCurrentTask()
        }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    let staging = try #require(stagingFolders(in: directory).first)
    #expect(try Data(contentsOf: staging.appending(path: "movie.mp4")) == newcomer)
    let remaining = try Set(FileManager.default.contentsOfDirectory(atPath: staging.path))
    #expect(remaining == ["movie.mp4", "moved.mp4"])
    #expect(!FileManager.default.fileExists(atPath: fixture.target.path) && fixture.sentinelIntact())
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyCancellationAfterPublishingStillReportsSuccess() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let (sources, plan, options, target) = (fixture.sources, fixture.plan, fixture.options, fixture.target)
    // Final progress is reported after the movie is published; cancelling there is too late to undo it.
    let job = Task {
        try await Unify.export(sources: sources, plan: plan, options: options, to: target, authorized: nil) {
            if $0 >= 1 { cancelCurrentTask() }
        }
    }
    let outcome = try await job.value
    #expect(job.isCancelled)
    #expect(outcome.result.url == target)
    #expect(await isMovie(target))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyCancellationAfterAReplacementStillReportsSuccess() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    let (sources, plan, options, target) = (fixture.sources, fixture.plan, fixture.options, fixture.target)
    let job = Task {
        try await Unify.export(sources: sources, plan: plan, options: options, to: target, authorized: authorized) {
            if $0 >= 1 { cancelCurrentTask() }
        }
    }
    let outcome = try await job.value
    #expect(job.isCancelled && outcome.replaced && outcome.result.url == target)
    #expect(await isMovie(target))
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

// MARK: Soundtrack validation

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifySoundtrackWithoutAudioFailsPlanningWithOrWithoutBeatSync() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let silentVideo = fixture.directory.appending(path: "silent.mp4")
    try await writeTestVideo(to: silentVideo)
    let picture = fixture.directory.appending(path: "cover.jpg")
    try Data("not really a jpeg".utf8).write(to: picture)
    for soundtrack in [silentVideo, picture] {
        for style in [UnifyStyle.slideshow, .beatSync] {
            var scored = safetyOptions(style)
            scored.audio.soundtrack = soundtrack
            await #expect(throws: LuttyError.self, "\(soundtrack.lastPathComponent) with \(style)") {
                try await Unify.prepare(fixture.sources, options: scored)
            }
        }
    }
    await #expect(throws: LuttyError.self) { try await Unify.validateSoundtrack(silentVideo) }
    await #expect(throws: LuttyError.self) { try await Unify.validateSoundtrack(fixture.directory) }

    // Silent audio is still a soundtrack: it plans with regular pacing and renders with an audio track.
    let silence = fixture.directory.appending(path: "silence.wav")
    try silentWAV(silence, seconds: 3)
    try await Unify.validateSoundtrack(silence)
    for style in [UnifyStyle.slideshow, .beatSync] {
        var scored = safetyOptions(style)
        scored.audio.soundtrack = silence
        let project = try await Unify.prepare(fixture.sources, options: scored)
        #expect(project.plan.hasAudio && !project.plan.beatSynced)
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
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
        directory = try folder()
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationSwapsOnlyTheAuthorizedFileAndDeletesOnlyIt() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let script = RenameScript()
    #expect(try stage.publish(script) == UnifyPublication(url: stage.target, replaced: true))
    #expect(script.flags == [swapFlag])
    #expect(stage.holds(stage.target, movieBytes, stage.movie))
    // The authorized file waits in private staging until cleanup, which removes only it.
    #expect(stage.holds(stage.staging.movie, Data("old movie".utf8), stage.authorized))
    stage.staging.finish()
    #expect(stage.holds(stage.target, movieBytes, stage.movie))
    #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationPutsBackAnItemThatRacedTheSwap() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    var intruder: UnifyFileIdentity?
    let script = RenameScript { index, _, live in
        // Between the identity check and the swap, another file takes the name.
        if index == 0 { intruder = try? plant("intruder", at: stage.target) }
        return live()
    }
    let publication = try stage.publish(script)
    #expect(publication == UnifyPublication(url: stage.sibling, replaced: false,
                                            redirected: "Saved as Reel-2.mp4 because Reel.mp4 changed after it was chosen for replacement."))
    #expect(script.flags == [swapFlag, swapFlag, exclusiveFlag])
    #expect(intruder != stage.authorized && stage.holds(stage.target, Data("intruder".utf8), intruder))
    #expect(stage.holds(stage.sibling, movieBytes, stage.movie))
    stage.staging.finish()
    #expect(stage.holds(stage.sibling, movieBytes, stage.movie))
    #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationPreservesTheDisplacedItemWhenRollbackFails() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    var intruder: UnifyFileIdentity?
    let script = RenameScript { index, _, live in
        guard index == 0 else { return EIO }
        intruder = try? plant("intruder", at: stage.target)
        return live()
    }
    let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(script.flags == [swapFlag, swapFlag])
    #expect(recovery.destination == stage.target && stage.recoveries == [recovery.folder.lastPathComponent])
    #expect(recovery.errorDescription?.contains(recovery.folder.path) == true)
    // The displaced item is kept, intact, and is never published as the movie.
    let kept = recovery.folder.appending(path: "movie.mp4")
    #expect(stage.holds(kept, Data("intruder".utf8), intruder))
    #expect(stage.holds(stage.target, movieBytes, stage.movie))
    #expect(!stage.exists(stage.sibling))
    stage.staging.finish()
    #expect(stage.holds(kept, Data("intruder".utf8), intruder))
    #expect(stage.hidden.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationNeverPublishesWhatARollbackBroughtBack() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    var intruder: UnifyFileIdentity?
    var third: UnifyFileIdentity?
    let script = RenameScript { index, _, live in
        if index == 0 { intruder = try? plant("intruder", at: stage.target) }
        // The destination changes again between the rollback check and the rollback swap.
        if index == 1 { third = try? plant("third", at: stage.target) }
        return live()
    }
    let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(script.flags == [swapFlag, swapFlag])
    #expect(stage.holds(stage.target, Data("intruder".utf8), intruder))
    #expect(!recovery.kept)
    #expect(stage.holds(recovery.folder.appending(path: "movie.mp4"), Data("third".utf8), third))
    #expect(!stage.exists(stage.sibling))
    stage.staging.finish()
    #expect(stage.holds(recovery.folder.appending(path: "movie.mp4"), Data("third".utf8), third))
    #expect(stage.hidden.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationDoesNotRollBackOverANewerDestination() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    var intruder: UnifyFileIdentity?
    var third: UnifyFileIdentity?
    let script = RenameScript { index, _, live in
        guard index == 0 else { return live() }
        intruder = try? plant("intruder", at: stage.target)
        let code = live()
        // Something replaces the published movie before the displaced item can be put back.
        third = try? plant("third", at: stage.target)
        return code
    }
    let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(script.flags == [swapFlag])
    #expect(stage.holds(stage.target, Data("third".utf8), third))
    #expect(stage.holds(recovery.folder.appending(path: "movie.mp4"), Data("intruder".utf8), intruder))
    #expect(!stage.exists(stage.sibling))
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationKeepsTheOriginalWhenASwapCannotBeConfirmed() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    var third: UnifyFileIdentity?
    let script = RenameScript { index, _, live in
        let code = live()
        // The swap took the authorized file, but the destination is replaced before it is verified.
        if index == 0 { third = try? plant("third", at: stage.target) }
        return code
    }
    let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(script.flags == [swapFlag])
    #expect(recovery.destination == stage.target && recovery.errorDescription?.contains(recovery.folder.path) == true)
    #expect(recovery.displaced && recovery.kept)
    #expect(recovery.errorDescription?.contains("is kept as movie.mp4") == true)
    // The authorized original is never deleted when the result cannot be confirmed.
    let kept = recovery.folder.appending(path: "movie.mp4")
    #expect(stage.holds(kept, Data("old movie".utf8), stage.authorized))
    #expect(stage.holds(stage.target, Data("third".utf8), third))
    stage.staging.finish()
    #expect(stage.holds(kept, Data("old movie".utf8), stage.authorized))
    #expect(stage.hidden.isEmpty && !stage.exists(stage.sibling) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationVerifiesExclusiveRenamesImmediately() throws {
    // At the requested name, after the authorized file vanished.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        var late: UnifyFileIdentity?
        let script = RenameScript { index, _, live in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            let code = live()
            if index == 1 { late = try? plant("late", at: stage.target) }
            return code
        }
        let error = try #require(throws: UnifyUnconfirmedPublication.self) { try stage.publish(script) }
        #expect(error.url == stage.target && script.flags == [swapFlag, exclusiveFlag])
        #expect(stage.holds(stage.target, Data("late".utf8), late))
        stage.staging.finish()
        #expect(stage.holds(stage.target, Data("late".utf8), late))
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // At a sibling name.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let newer = try plant("newer", at: stage.target)
        var late: UnifyFileIdentity?
        let script = RenameScript { index, _, live in
            let code = live()
            if index == 0 { late = try? plant("late", at: stage.sibling) }
            return code
        }
        let error = try #require(throws: UnifyUnconfirmedPublication.self) { try stage.publish(script) }
        #expect(error.url == stage.sibling && script.flags == [exclusiveFlag])
        #expect(stage.holds(stage.target, Data("newer".utf8), newer))
        #expect(stage.holds(stage.sibling, Data("late".utf8), late))
        stage.staging.finish()
        #expect(stage.holds(stage.sibling, Data("late".utf8), late))
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [ENOTSUP, EINVAL])
func unifyPublicationWithoutAtomicSwapNeverOverwrites(code: Int32) throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let script = RenameScript { _, flags, live in flags == swapFlag ? code : live() }
    #expect(try stage.publish(script) == UnifyPublication(
        url: stage.sibling, replaced: false,
        redirected: "Saved as Reel-2.mp4 because this volume cannot replace Reel.mp4 atomically."))
    // Never a plain, overwriting rename.
    #expect(script.flags == [swapFlag, exclusiveFlag])
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
    #expect(stage.holds(stage.sibling, movieBytes, stage.movie))
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [ENOTSUP, EXDEV])
func unifyPublicationCopiesExclusivelyWhereExclusiveRenameIsUnsupported(code: Int32) throws {
    // Like ExFAT: neither atomic swap nor exclusive rename. The movie is copied into a newly created file
    // under a new name; nothing is replaced and the staged original is removed by cleanup.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript { _, _, _ in code }
        #expect(try stage.publish(script) == UnifyPublication(
            url: stage.sibling, replaced: false,
            redirected: "Saved as Reel-2.mp4 because this volume cannot replace Reel.mp4 atomically."))
        #expect(script.flags == [swapFlag, exclusiveFlag])
        #expect(try Data(contentsOf: stage.sibling) == movieBytes)
        #expect(UnifyFileIdentity.regularFile(at: stage.sibling) != stage.movie)
        #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
        #expect(stage.holds(stage.staging.movie, movieBytes, stage.movie))
        stage.staging.finish()
        #expect(try Data(contentsOf: stage.sibling) == movieBytes)
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // A name taken before the copy is skipped, never overwritten.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        var racer: UnifyFileIdentity?
        let script = RenameScript { index, _, _ in
            if index == 1 { racer = try? plant("racer", at: stage.sibling) }
            return code
        }
        #expect(try stage.publish(script).url == stage.named("Reel-3.mp4"))
        #expect(script.flags == [swapFlag, exclusiveFlag, exclusiveFlag])
        #expect(stage.holds(stage.sibling, Data("racer".utf8), racer))
        #expect(try Data(contentsOf: stage.named("Reel-3.mp4")) == movieBytes)
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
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
        #expect(script.flags == [swapFlag, exclusiveFlag])
        #expect(try Data(contentsOf: stage.target) == movieBytes)
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // A failed copy stops with its reason and leaves nothing published.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript(copy: { _, _, _ in .failure(UnifyErrno(EIO)) }) { _, _, _ in code }
        let error = try #require(throws: UnifyPublicationFailure.self) { try stage.publish(script) }
        #expect(error.url == stage.sibling && error.errnoCode == EIO)
        #expect(error.localizedDescription.contains(String(cString: strerror(EIO))))
        #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && !stage.exists(stage.sibling))
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyNeverReplacesAndChecksItsSource() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "movie.mp4")
    let movie = try plant("rendered movie", at: source)
    let taken = directory.appending(path: "taken.mp4")
    let existing = try plant("existing", at: taken)
    #expect(UnifyFileSystem.copyExclusively(source, expected: movie, to: taken) == .failure(UnifyErrno(EEXIST)))
    #expect((try? Data(contentsOf: taken)) == Data("existing".utf8) && UnifyFileIdentity.regularFile(at: taken) == existing)
    // A source that is no longer the expected movie is not copied.
    let fresh = directory.appending(path: "fresh.mp4")
    #expect(UnifyFileSystem.copyExclusively(source, expected: existing, to: fresh) == .failure(UnifyErrno(ESTALE)))
    #expect(UnifyFileIdentity.item(at: fresh) == nil)
    let copy = try UnifyFileSystem.copyExclusively(source, expected: movie, to: fresh).get()
    #expect(UnifyFileIdentity.regularFile(at: fresh) == copy && copy != movie)
    #expect((try? Data(contentsOf: fresh)) == Data("rendered movie".utf8))
    #expect(UnifyFileIdentity.regularFile(at: source) == movie)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyRetriesInterruptedAndShortWrites() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    var writes = 0
    var flushes = 0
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
    let identity = try UnifyFileSystem.copyExclusively(stage.staging.movie, expected: stage.movie, to: stage.sibling,
                                                       io: io).get()
    #expect(writes > 2 && flushes == 2)
    #expect(stage.holds(stage.sibling, movieBytes, identity))
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyCancellationBeforeCreationLeavesNothing() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let task = Task.detached {
        cancelCurrentTask()
        return UnifyFileSystem.copyExclusively(stage.staging.movie, expected: stage.movie, to: stage.sibling)
    }
    let result = await task.value
    guard case let .failure(error) = result else {
        Issue.record("A cancelled copy unexpectedly succeeded.")
        return
    }
    #expect(error.code == ECANCELED && !stage.exists(stage.sibling))
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [false, true])
func unifyExclusiveCopyReportsTheAttemptedSiblingAfterMidCopyCancellation(movePartial: Bool) async throws {
    let chunkSize = 1024 * 1024
    let bytes = Data(repeating: 0x4C, count: chunkSize + 16)
    let stage = try Stage(bytes: bytes)
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let moved = stage.named("moved-partial.mp4")
    let task = Task.detached {
        let script = RenameScript(copy: { source, movie, url in
            var io = UnifyFileSystem.CopyIO()
            io.write = { fd, buffer, count in
                #expect(count == chunkSize)
                let written = Darwin.write(fd, buffer, count)
                #expect(written == count)
                if movePartial {
                    do {
                        try FileManager.default.moveItem(at: url, to: moved)
                        try plant("distinct late occupant", at: url)
                    } catch {
                        Issue.record(error)
                    }
                }
                cancelCurrentTask()
                return written
            }
            return UnifyFileSystem.copyExclusively(source, expected: movie, to: url, io: io)
        }) { _, _, _ in ENOTSUP }
        return try stage.publish(script)
    }
    let error = try await #require(throws: UnifyPartialPublication.self) { try await task.value }
    #expect(error.url == stage.sibling && error.localizedDescription.contains(stage.sibling.path))
    #expect(error.localizedDescription.contains("cancelled"))
    #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: stage.target)
        == .needsAttention(error.localizedDescription, url: stage.sibling))
    #expect(try Data(contentsOf: movePartial ? moved : stage.sibling) == bytes.prefix(chunkSize))
    if movePartial {
        #expect(try Data(contentsOf: stage.sibling) == Data("distinct late occupant".utf8))
    }
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.sentinelIntact())
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyCanReportCleanCancellationAfterUnlink() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let task = Task.detached {
        let script = RenameScript(copy: { source, movie, url in
            let io = UnifyFileSystem.CopyIO(write: { fd, bytes, count in
                let written = Darwin.write(fd, bytes, min(4, count))
                #expect(unlink(url.path) == 0)
                do { try plant("distinct late occupant", at: url) }
                catch { Issue.record(error) }
                cancelCurrentTask()
                return written
            })
            return UnifyFileSystem.copyExclusively(source, expected: movie, to: url, io: io)
        }) { _, _, _ in ENOTSUP }
        return try stage.publish(script)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try Data(contentsOf: stage.sibling) == Data("distinct late occupant".utf8))
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [false, true])
func unifyExclusiveCopyReportsFlushOrCloseFailureEvenWhenCancelled(failClose: Bool) async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let task = Task.detached {
        let script = RenameScript(copy: { source, movie, url in
            let io = UnifyFileSystem.CopyIO(sync: { fd in
                if failClose { return fsync(fd) }
                cancelCurrentTask()
                errno = EIO
                return -1
            }, close: { fd in
                let result = Darwin.close(fd)
                guard failClose else { return result }
                cancelCurrentTask()
                errno = EIO
                return -1
            })
            return UnifyFileSystem.copyExclusively(source, expected: movie, to: url, io: io)
        }) { _, _, _ in ENOTSUP }
        return try stage.publish(script)
    }
    let error = try await #require(throws: UnifyPartialPublication.self) { try await task.value }
    #expect(error.url == stage.sibling && error.localizedDescription.contains(String(cString: strerror(EIO))))
    #expect(try Data(contentsOf: stage.sibling) == movieBytes)
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyReportsAnEmptyDestinationAfterWriteFailure() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let script = RenameScript(copy: { source, movie, url in
        let io = UnifyFileSystem.CopyIO(write: { _, _, _ in 0 })
        return UnifyFileSystem.copyExclusively(source, expected: movie, to: url, io: io)
    }) { _, _, _ in ENOTSUP }
    let error = try #require(throws: UnifyPartialPublication.self) { try stage.publish(script) }
    #expect(error.url == stage.sibling && error.localizedDescription.contains(String(cString: strerror(EIO))))
    #expect(try Data(contentsOf: stage.sibling).isEmpty)
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExclusiveCopyCancellationAfterVerificationKeepsSuccess() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let task = Task.detached {
        let outcome = try stage.publish(RenameScript { _, _, _ in ENOTSUP })
        cancelCurrentTask()
        return outcome
    }
    let outcome = try await task.value
    #expect(outcome.url == stage.sibling && !outcome.replaced)
    #expect(try Data(contentsOf: stage.sibling) == movieBytes)
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationHandlesAnAuthorizedFileThatVanishes() throws {
    // Gone just before the swap: the movie is published at the destination, exclusively.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let script = RenameScript { index, _, live in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            return live()
        }
        #expect(try stage.publish(script) == UnifyPublication(url: stage.target, replaced: false))
        #expect(script.flags == [swapFlag, exclusiveFlag])
        #expect(stage.holds(stage.target, movieBytes, stage.movie))
        stage.staging.finish()
        #expect(stage.holds(stage.target, movieBytes, stage.movie))
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // A newcomer claims the free name first: it is kept and the movie goes to a sibling.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        var newcomer: UnifyFileIdentity?
        let script = RenameScript { index, _, live in
            if index == 0 { try? FileManager.default.removeItem(at: stage.target) }
            if index == 1 { newcomer = try? plant("newcomer", at: stage.target) }
            return live()
        }
        #expect(try stage.publish(script).url == stage.sibling)
        #expect(script.flags == [swapFlag, exclusiveFlag, exclusiveFlag])
        #expect(stage.holds(stage.target, Data("newcomer".utf8), newcomer))
        #expect(stage.holds(stage.sibling, movieBytes, stage.movie))
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationNeverMovesAnUnauthorizedDestination() throws {
    for kind in ["newer file", "folder", "link to a sibling"] {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        switch kind {
        case "folder":
            try FileManager.default.removeItem(at: stage.target)
            try FileManager.default.createDirectory(at: stage.target, withIntermediateDirectories: false)
        case "link to a sibling":
            try FileManager.default.removeItem(at: stage.target)
            try FileManager.default.createSymbolicLink(at: stage.target, withDestinationURL: stage.sentinel)
        default:
            try plant(kind, at: stage.target)
        }
        let present = try #require(UnifyFileIdentity.item(at: stage.target))
        let script = RenameScript()
        #expect(try stage.publish(script).url == stage.sibling, "\(kind)")
        #expect(script.flags == [exclusiveFlag], "\(kind)")
        #expect(UnifyFileIdentity.item(at: stage.target) == present, "\(kind)")
        #expect(stage.holds(stage.sibling, movieBytes, stage.movie), "\(kind)")
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact(), "\(kind)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationTreatsAnUncheckableDestinationAsTaken() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let target = stage.target
    // A failed check is never read as "nothing there": no exclusive publish or swap is tried at the name.
    let script = RenameScript(lookup: { $0 == target ? .unreadable(EACCES) : UnifyPathState.at($0) })
    #expect(try stage.publish(script) == UnifyPublication(
        url: stage.sibling, replaced: false,
        redirected: "Saved as Reel-2.mp4 because Reel.mp4 could not be checked (\(String(cString: strerror(EACCES))))."))
    #expect(script.flags == [exclusiveFlag])
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
    #expect(stage.holds(stage.sibling, movieBytes, stage.movie))
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationFallbackSkipsTakenNamesAndStopsOnFailure() throws {
    // Names taken on disk, taken by a racing writer, and reported as taken are all skipped.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let newer = try plant("newer", at: stage.target)
        var racer: UnifyFileIdentity?
        let script = RenameScript { index, _, live in
            switch index {
            case 0:
                racer = try? plant("racer", at: stage.sibling)
                return live()
            case 1: return EEXIST
            default: return live()
            }
        }
        #expect(try stage.publish(script) == UnifyPublication(
            url: stage.named("Reel-4.mp4"), replaced: false,
            redirected: "Saved as Reel-4.mp4 because Reel.mp4 changed after it was chosen for replacement."))
        #expect(script.flags == [exclusiveFlag, exclusiveFlag, exclusiveFlag])
        #expect(stage.holds(stage.target, Data("newer".utf8), newer))
        #expect(stage.holds(stage.sibling, Data("racer".utf8), racer))
        #expect(!stage.exists(stage.named("Reel-3.mp4")))
        #expect(stage.holds(stage.named("Reel-4.mp4"), movieBytes, stage.movie))
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // After a raced swap is put back, a taken sibling is still skipped.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        var intruder: UnifyFileIdentity?
        var racer: UnifyFileIdentity?
        let script = RenameScript { index, _, live in
            if index == 0 { intruder = try? plant("intruder", at: stage.target) }
            if index == 2 { racer = try? plant("racer", at: stage.sibling) }
            return live()
        }
        #expect(try stage.publish(script).url == stage.named("Reel-3.mp4"))
        #expect(script.flags == [swapFlag, swapFlag, exclusiveFlag, exclusiveFlag])
        #expect(stage.holds(stage.target, Data("intruder".utf8), intruder))
        #expect(stage.holds(stage.sibling, Data("racer".utf8), racer))
        #expect(stage.holds(stage.named("Reel-3.mp4"), movieBytes, stage.movie))
        stage.staging.finish()
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // Every candidate is taken: the search is bounded, nothing is published, and cleanup removes only the movie.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let newer = try plant("newer", at: stage.target)
        let script = RenameScript { _, _, _ in EEXIST }
        let error = try #require(throws: UnifyPublicationFailure.self) { try stage.publish(script) }
        #expect(error.errnoCode == EEXIST)
        #expect(UnifyInterruption.classify(error, cancelRequested: true) == .failed(error.localizedDescription))
        #expect(error.localizedDescription.contains("Could not find a free name beside Reel.mp4"))
        #expect(script.flags == Array(repeating: exclusiveFlag, count: 8))
        #expect(stage.holds(stage.target, Data("newer".utf8), newer))
        stage.staging.finish()
        #expect(stage.names.filter { $0.hasPrefix("Reel") }.sorted() == ["Reel-1.mp4", "Reel.mp4"])
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
    // Any other failure stops at once with its reason.
    do {
        let stage = try Stage()
        defer { try? FileManager.default.removeItem(at: stage.directory) }
        let newer = try plant("newer", at: stage.target)
        let script = RenameScript { _, _, _ in EACCES }
        let error = try #require(throws: UnifyPublicationFailure.self) { try stage.publish(script) }
        #expect(error.errnoCode == EACCES)
        #expect(UnifyInterruption.classify(error, cancelRequested: true) == .failed(error.localizedDescription))
        #expect(error.localizedDescription.contains(String(cString: strerror(EACCES))))
        #expect(script.flags == [exclusiveFlag])
        #expect(stage.holds(stage.target, Data("newer".utf8), newer))
        stage.staging.finish()
        #expect(stage.names.filter { $0.hasPrefix("Reel") }.sorted() == ["Reel-1.mp4", "Reel.mp4"])
        #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationReportsRecoveryEvenWhenCancelled() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let script = RenameScript { index, _, live in
        guard index == 0 else { return EIO }
        _ = try? plant("intruder", at: stage.target)
        return live()
    }
    // Publication has no cancellation point: a cancelled export still reports where the displaced item is.
    let job = Task { () throws -> UnifyPublication in
        withUnsafeCurrentTask { $0?.cancel() }
        return try stage.publish(script)
    }
    let result = await job.result
    guard case let .failure(error) = result else {
        Issue.record("A cancelled publication that displaced an item must report recovery")
        return
    }
    let recovery = try #require(error as? UnifyPublicationRecovery)
    #expect(stage.recoveries == [recovery.folder.lastPathComponent])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStagingPublishesAndDeletesOnlyTheMovieItRendered() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let stranger = try plant("stranger", at: stage.staging.folder.appending(path: "stranger.mp4"))
    // Something else now sits at the movie's name: it is neither swapped in, published nor deleted.
    let impostor = try plant("impostor", at: stage.staging.movie)
    let script = RenameScript()
    let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(script.flags.isEmpty)
    // Nothing was moved: the wording must not claim that an item was displaced from the destination.
    #expect(!recovery.displaced && recovery.kept)
    #expect(recovery.errorDescription?.contains("Reel.mp4 was not changed") == true)
    #expect(recovery.errorDescription?.contains("moved away") == false)
    #expect(recovery.errorDescription?.contains(recovery.folder.path) == true)
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
    stage.staging.finish()
    #expect(stage.holds(recovery.folder.appending(path: "movie.mp4"), Data("impostor".utf8), impostor))
    #expect(stage.holds(recovery.folder.appending(path: "stranger.mp4"), Data("stranger".utf8), stranger))
    #expect(!stage.exists(stage.sibling) && stage.sentinelIntact())

    // Without a publication, cleanup deletes the movie and leaves anything it does not own, files and
    // folders alike, so the staging folder stays.
    let other = try Stage()
    defer { try? FileManager.default.removeItem(at: other.directory) }
    let leftover = try plant("leftover", at: other.staging.folder.appending(path: "leftover.mp4"))
    let nested = other.staging.folder.appending(path: "nested", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
    let deep = try plant("deep", at: nested.appending(path: "deep.mp4"))
    other.staging.finish()
    #expect(!other.exists(other.staging.movie))
    #expect(other.holds(other.staging.folder.appending(path: "leftover.mp4"), Data("leftover".utf8), leftover))
    #expect(other.holds(nested.appending(path: "deep.mp4"), Data("deep".utf8), deep))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStagingIsOwnerOnlyAndCleansOnlyItsOriginalFolder() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    #expect(mode(of: stage.staging.folder) == 0o700)
    let original = stage.staging.folder
    // The staging folder is moved away and another folder, then a link, takes its path.
    let moved = stage.named("moved")
    try FileManager.default.moveItem(at: original, to: moved)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
    let lookalike = try plant("lookalike", at: original.appending(path: "movie.mp4"))
    stage.staging.finish()
    #expect(stage.holds(original.appending(path: "movie.mp4"), Data("lookalike".utf8), lookalike))
    #expect(stage.holds(moved.appending(path: "movie.mp4"), movieBytes, stage.movie))

    try FileManager.default.removeItem(at: original)
    try FileManager.default.createSymbolicLink(at: original, withDestinationURL: moved)
    stage.staging.finish()
    #expect(UnifyFileIdentity.item(at: original) != nil && UnifyFileIdentity.regularFile(at: original) == nil)
    #expect(stage.holds(moved.appending(path: "movie.mp4"), movieBytes, stage.movie))

    // A private folder of its own is created owner-only too.
    let folder = try UnifyPrivateFolder(in: stage.directory, prefix: ".lutty-")
    #expect(mode(of: folder.url) == 0o700 && folder.isIntact && folder.enforcesOwnership)
    folder.removeIfEmpty()
    #expect(!stage.exists(folder.url))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyDestinationCheckSeparatesMissingFromUncheckable() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "a.mp4")
    let identity = try plant("12345", at: file)
    let link = directory.appending(path: "link.mp4")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    func kind(_ url: URL) -> String {
        switch UnifyDestination.check(url) {
        case .missing: "missing"
        case let .regularFile(observed): observed.identity == identity && observed.size == 5 ? "file" : "other file"
        case .otherItem: "other"
        case let .unreadable(reason): reason
        }
    }
    #expect(kind(directory.appending(path: "none.mp4")) == "missing")
    #expect(kind(file) == "file")
    #expect(kind(directory) == "other" && kind(link) == "other")
    // A path through a file cannot be checked: it is reported, never treated as free.
    #expect(kind(file.appending(path: "child.mp4")) == "Could not check child.mp4: \(String(cString: strerror(ENOTDIR))).")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyReplacementPromptDescribesIdentitySemantics() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "Reel.mp4")
    try plant("12345", at: file)
    let observed = try #require(UnifyObservedFile.regularFile(at: file))
    let prompt = observed.replacementPrompt(for: file)
    #expect(prompt.title == "Replace “Reel.mp4”?")
    // It shows the observed file and promises only what an export of that identity does.
    #expect(prompt.detail.contains(ByteCountFormatter.string(fromByteCount: 5, countStyle: .file)))
    #expect(prompt.detail.contains("even if it was edited meanwhile"))
    #expect(prompt.detail.contains("a different file takes its name first"))
    #expect(prompt.detail.contains("cannot swap files safely"))
    #expect(prompt.detail.contains("saved as “Reel.mp4”"))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyExportHistoryTrimsOnlyFinishedRows() {
    struct Row: Equatable {
        let id: Int
        let active: Bool
    }
    // Newest first; the two oldest rows are still running.
    let rows = (0..<14).map { Row(id: $0, active: $0 >= 12) }
    let trimmed = UnifyExportHistory.trimmed(rows, limit: 12) { $0.active }
    #expect(trimmed.map(\.id) == Array(0..<10) + [12, 13])
    // Under the limit nothing changes; when everything is running nothing is dropped.
    #expect(UnifyExportHistory.trimmed(Array(rows.prefix(5)), limit: 12) { $0.active } == Array(rows.prefix(5)))
    let running = (0..<14).map { Row(id: $0, active: true) }
    #expect(UnifyExportHistory.trimmed(running, limit: 12) { $0.active } == running)
    let mixed = (0..<14).map { Row(id: $0, active: $0.isMultiple(of: 2)) }
    #expect(UnifyExportHistory.trimmed(mixed, limit: 12) { $0.active }.map(\.id) == Array(0..<11) + [12])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyFileIdentityFollowsTheFileNotTheName() throws {
    let directory = try folder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "a.mp4")
    let first = try plant("one", at: file)
    // Rewriting in place keeps the file; a new file under the same name does not.
    let handle = try FileHandle(forWritingTo: file)
    try handle.write(contentsOf: Data("two".utf8))
    try handle.close()
    #expect(UnifyFileIdentity.regularFile(at: file) == first)
    let second = try plant("three", at: file)
    #expect(second != first)
    // A hard link shares the identity; a symbolic link is not a regular file but resolves to its target.
    let hard = directory.appending(path: "b.mp4")
    try FileManager.default.linkItem(at: file, to: hard)
    #expect(UnifyFileIdentity.regularFile(at: hard) == second)
    let soft = directory.appending(path: "c.mp4")
    try FileManager.default.createSymbolicLink(at: soft, withDestinationURL: file)
    #expect(UnifyFileIdentity.regularFile(at: soft) == nil && UnifyFileIdentity.resolved(soft) == second)
    #expect(UnifyFileIdentity.item(at: soft) != nil && UnifyFileIdentity.item(at: soft) != second)
    // An observation reads identity, size and date from one lstat, and only for regular files.
    let observed = try #require(UnifyObservedFile.regularFile(at: file))
    #expect(observed.identity == second && observed.size == 5)
    #expect(UnifyObservedFile.regularFile(at: soft) == nil && UnifyObservedFile.regularFile(at: directory) == nil)
}

// Pre-creation I/O errors in the missing-authorized-name and sibling branches keep their cause and attempted
// location through the shared classifier, even with a cancellation pending, and never claim retained bytes.

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyMissingNameCreationErrorKeepsItsCauseWhenCancelled() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    // The authorized file was deleted, so the movie is published exclusively at the requested name.
    try FileManager.default.removeItem(at: stage.target)
    let script = RenameScript { _, flags, _ in flags == exclusiveFlag ? EIO : ENOTSUP }
    let task = Task.detached {
        cancelCurrentTask()
        return try stage.publish(script)
    }
    let error = try await #require(throws: UnifyPublicationFailure.self) { try await task.value }
    let reason = String(cString: strerror(EIO))
    let message = "Could not save Reel.mp4: \(reason). Lutty did not leave a file at \(stage.target.path)."
    #expect(script.flags == [exclusiveFlag])
    #expect(error.url == stage.target && error.errnoCode == EIO && error.localizedDescription == message)
    #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: stage.target) == .failed(message))
    #expect(ExportJobOutcome.interrupted(by: error, cancelRequested: true, destination: stage.target)
        == ExportJobOutcome(state: .failed, detail: message, remaining: nil, diskFull: false))
    #expect(!stage.exists(stage.target) && !stage.exists(stage.sibling))
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifySiblingCreationErrorNamesTheAttemptedSiblingWhenCancelled() async throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    // The volume cannot swap, and creating the sibling fails before anything is created.
    let script = RenameScript { _, flags, _ in flags == swapFlag ? ENOTSUP : EIO }
    let task = Task.detached {
        cancelCurrentTask()
        return try stage.publish(script)
    }
    let error = try await #require(throws: UnifyPublicationFailure.self) { try await task.value }
    let reason = String(cString: strerror(EIO))
    let message = "Could not save the video as Reel-2.mp4 beside Reel.mp4 after this volume cannot replace Reel.mp4 "
        + "atomically: \(reason). Lutty did not leave a file at \(stage.sibling.path)."
    #expect(script.flags == [swapFlag, exclusiveFlag])
    #expect(error.url == stage.sibling && error.errnoCode == EIO && error.localizedDescription == message)
    #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: stage.target) == .failed(message))
    #expect(!message.contains("may remain"))
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized) && !stage.exists(stage.sibling))
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.recoveries.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPublicationCreationErrorReportsDiskFull() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let script = RenameScript { _, flags, _ in flags == swapFlag ? ENOTSUP : ENOSPC }
    let error = try #require(throws: UnifyPublicationFailure.self) { try stage.publish(script) }
    #expect(ExportFailure.isDiskFull(error))
    #expect(UnifyInterruption.fileSystemReason(error) == String(cString: strerror(ENOSPC)))
    stage.staging.finish()
    #expect(stage.hidden.isEmpty && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyRecoveryReportsLastKnownLocationWhenTheDisplacedItemIsGone() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let script = RenameScript { index, _, live in
        let code = live()
        // The swap succeeded, then whatever it moved into staging disappeared before it was verified.
        if index == 0 { unlink(stage.staging.movie.path) }
        return code
    }
    let recovery = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(script.flags == [swapFlag])
    #expect(recovery.displaced && !recovery.kept)
    let description = try #require(recovery.errorDescription)
    #expect(description.contains("could not verify the identity of the item moved away from Reel.mp4"))
    #expect(description.contains("the recovery location \(recovery.folder.path)"))
    #expect(!description.contains("is kept as"))
    #expect(stage.holds(stage.target, movieBytes, stage.movie) && stage.recoveries == [recovery.folder.lastPathComponent])
    #expect(!stage.exists(stage.sibling) && stage.sentinelIntact())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyRecoveryChecksTheStagingDirectoryIdentity() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let original = stage.staging.folder
    let moved = stage.directory.appending(path: "moved")
    try FileManager.default.moveItem(at: original, to: moved)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
    let other = try plant("replacement", at: stage.staging.movie)
    let error = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(RenameScript()) }
    #expect(!error.displaced && !error.kept)
    #expect(error.localizedDescription.contains("was last at"))
    stage.staging.finish()
    #expect(stage.holds(stage.staging.movie, Data("replacement".utf8), other))
    #expect(stage.holds(moved.appending(path: "movie.mp4"), movieBytes, stage.movie))
    #expect(stage.holds(stage.target, Data("old movie".utf8), stage.authorized))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyRecoveryDoesNotIdentifyASubstituteAsTheDisplacedFile() throws {
    let stage = try Stage()
    defer { try? FileManager.default.removeItem(at: stage.directory) }
    let moved = stage.directory.appending(path: "displaced")
    var substitute: UnifyFileIdentity?
    let script = RenameScript { index, _, live in
        guard index == 0 else { return EIO }
        let code = live()
        if code == 0 {
            try? FileManager.default.moveItem(at: stage.staging.movie, to: moved)
            substitute = try? plant("different", at: stage.staging.movie)
        }
        return code
    }
    let error = try #require(throws: UnifyPublicationRecovery.self) { try stage.publish(script) }
    #expect(error.displaced && !error.kept && !error.localizedDescription.contains("is kept as"))
    stage.staging.finish()
    #expect(stage.holds(moved, Data("old movie".utf8), stage.authorized))
    #expect(stage.holds(error.folder.appending(path: "movie.mp4"), Data("different".utf8), substitute))
    #expect(stage.holds(stage.target, movieBytes, stage.movie))
}
