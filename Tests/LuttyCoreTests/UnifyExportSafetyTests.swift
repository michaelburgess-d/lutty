@preconcurrency import AVFoundation
import CoreImage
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
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix(".lutty") }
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
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: fixture.target, authorized: nil)
    }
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
    #expect(await isMovie(fixture.target))
    #expect(UnifyFileIdentity.regularFile(at: fixture.target) != authorized)
    // The X-1 sibling is someone else's file: it is neither used for staging nor deleted.
    #expect(fixture.sentinelIntact() && fixture.leftovers.isEmpty)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyReplacementRefusesAFileThatChangedBeforeRendering() async throws {
    let fixture = try await Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    try Data("old movie".utf8).write(to: fixture.target)
    let authorized = try #require(UnifyFileIdentity.regularFile(at: fixture.target))
    try FileManager.default.removeItem(at: fixture.target)
    try Data("newer file".utf8).write(to: fixture.target)
    await #expect(throws: LuttyError.self) {
        try await Unify.export(sources: fixture.sources, plan: fixture.plan, options: fixture.options,
                               to: fixture.target, authorized: authorized)
    }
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
    #expect(!outcome.replaced && outcome.redirected != nil)
    #expect(outcome.result.url.lastPathComponent == "Reel-2.mp4")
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
