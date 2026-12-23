import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

// The default input of a clip nobody has opened must match what the viewer gives it when it opens the clip.
// The viewer reads the tag with the format descriptions it loads (`CameraLogTags.tag(of:descriptions:)`); library ingest, batch
// export, Automation, Unify, generation and the CLI read it with `CameraLogTags.inspect`. Both feed
// `PreviewMedia.defaultInput`, which `resolvedGrade` (app) and `Decision(file:)` (CLI) use.
@Suite(.timeLimit(.minutes(1)))
struct CameraLogDefaultsTests {
    // A 2,048-record cap dropped the tags of a larger library, so its Apple Log clips resolved to Display and the
    // app's export waited for ever.
    @Test(.fastTest) func aFullLibraryKeepsEveryTag() {
        let clips = (0..<MediaFiles.limit).map { URL(fileURLWithPath: "/Volumes/Card/FULL_\($0).mov") }
        let tags = PreviewMedia.CameraLogTags()
        let (known, missing) = (clips.prefix(clips.count / 2), clips.dropFirst(clips.count / 2))
        for clip in known { tags.record(.appleLog, for: clip) }
        for clip in missing { tags.record(.appleLog, for: clip) }
        #expect(clips.allSatisfy { tags.profile(for: $0) == .some(.appleLog) })

        // A workspace can hold more files than one folder scan returns.
        let larger = (0..<(PreviewMedia.CameraLogTags.defaultRecordLimit + 50)).map {
            (source: URL(fileURLWithPath: "/Volumes/Card/LARGE_\($0).mov"),
             record: PreviewMedia.CameraLogTags.Record(profile: .appleLog, revision: nil))
        }
        tags.seed(larger)
        #expect(larger.allSatisfy { tags.profile(for: $0.source) == .some(.appleLog) })

        // Without a larger request the oldest records still make room for new ones.
        let bounded = PreviewMedia.CameraLogTags()
        for clip in larger { bounded.record(.appleLog, for: clip.source) }
        #expect(bounded.profile(for: larger[0].source) == nil)
        #expect(bounded.profile(for: larger[larger.count - 1].source) == .some(.appleLog))
    }

    @available(macOS 14.2, *)
    @Test(.tags(.media), .mediaTest) func neverOpenedTaggedClipDefaultsLikeTheViewer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-camera-tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tagged = folder.appending(path: "IMG_0001.mov")
        let plain = folder.appending(path: "IMG_0002.mov")
        try await Self.writeClip(to: tagged, appleLog: true)
        try await Self.writeClip(to: plain, appleLog: false)

        // The viewer path: descriptions loaded with the track when the clip opens.
        let viewer = PreviewMedia.CameraLogTags()
        for clip in [tagged, plain] {
            viewer.record(await viewer.tag(of: clip, descriptions: try await Self.descriptions(clip)), for: clip)
        }
        #expect(viewer.profile(for: tagged) == .some(.appleLog))
        #expect(viewer.profile(for: plain) == .some(nil))

        // The never-opened path: ingest, batch, Unify and the CLI.
        let library = PreviewMedia.CameraLogTags()
        let changed = await library.inspect([tagged, plain, folder.appending(path: "still.jpg")])
        #expect(Set(changed) == [tagged, plain], "both clips are newly known; stills are not inspected")
        #expect(library.record(for: tagged)?.profile == .appleLog)
        #expect(library.record(for: tagged)?.revision == UnifyFileFingerprint.resolved(tagged))
        #expect(library.profile(for: plain) == .some(nil))

        for source in [tagged, plain] {
            let opened = PreviewMedia.defaultInput(for: source, inherited: nil, detected: viewer.profile(for: source))
            let neverOpened = PreviewMedia.defaultInput(for: source, inherited: nil, detected: library.profile(for: source))
            #expect(opened == neverOpened, "\(source.lastPathComponent)")
        }
        #expect(PreviewMedia.defaultInput(for: tagged, inherited: nil, detected: library.profile(for: tagged)) == .appleLog)
        #expect(PreviewMedia.defaultInput(for: plain, inherited: nil, detected: library.profile(for: plain)) == .display)
        // An explicit folder input, Display included, wins over the tag.
        #expect(PreviewMedia.defaultInput(for: tagged, inherited: .display, detected: library.profile(for: tagged)) == .display)
        #expect(PreviewMedia.defaultInput(for: tagged, inherited: .slog3Cine,
                                          detected: library.profile(for: tagged)) == .slog3Cine)

        // Unchanged files are not read again, and a clip the viewer opens keeps the revision that says so.
        let known = try #require(library.record(for: tagged))
        #expect(!library.record(.appleLog, for: tagged))
        #expect(library.record(for: tagged) == known)
        #expect(await library.inspect([tagged, plain]).isEmpty)

        // CLI workspaces store records as JSON. One that knows nothing never replaces one that does.
        let stored = PreviewMedia.CameraLogTags()
        stored.seed(try JSONDecoder().decode(PreviewMedia.CameraLogTags.Record.self, from: JSONEncoder().encode(known)), for: tagged)
        stored.seed(.init(profile: nil, revision: nil), for: tagged)
        #expect(stored.record(for: tagged) == known)
        // A different tag drops the revision.
        #expect(stored.record(nil, for: tagged))
        #expect(stored.record(for: tagged) == .init(profile: nil, revision: nil))

        // Replaced at the same path by an untagged clip: the next inspection reads the new file.
        try FileManager.default.removeItem(at: tagged)
        try FileManager.default.copyItem(at: plain, to: tagged)
        #expect(await library.inspect([tagged]) == [tagged])
        #expect(library.profile(for: tagged) == .some(nil))
        #expect(PreviewMedia.defaultInput(for: tagged, inherited: nil, detected: library.profile(for: tagged)) == .display)

        // A missing file keeps its last known tag until it returns.
        let moving = folder.appending(path: "IMG_0003.mov")
        try await Self.writeClip(to: moving, appleLog: true)
        #expect(await library.inspect(moving).profile == .appleLog)
        try FileManager.default.removeItem(at: moving)
        #expect(await library.inspect(moving).profile == .appleLog)

        // The shared cache the app's `resolvedGrade` and the CLI's `Decision(file:)` read without `detected`.
        let shared = folder.appending(path: "IMG_0004.mov")
        try await Self.writeClip(to: shared, appleLog: true)
        #expect(PreviewMedia.defaultInput(for: shared, inherited: nil) == .display, "unknown until inspected")
        await PreviewMedia.CameraLogTags.shared.inspect(shared)
        #expect(PreviewMedia.defaultInput(for: shared, inherited: nil) == .appleLog)
    }

    // Sony names S-Log3 only in its own metadata, which AVFoundation does not show.
    @Test(.tags(.media), .fastTest) func sonyLogClipDefaultsToItsProfileEverywhere() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-sony-tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appending(path: "C0001.MOV"), sidecar = folder.appending(path: "C0001M01.XML")
        try await Self.writeClip(to: clip, appleLog: false)
        let untagged = try Data(contentsOf: clip)
        let xml = SonyFixture.xml(frames: 10, format: "10p")
        let meta = SonyFixture.box("meta", SonyFixture.be(0, 4), SonyFixture.box("hdlr", SonyFixture.be(0, 8), Array("nrtm".utf8)),
                                   SonyFixture.box("xml ", SonyFixture.be(0, 4), xml))
        try (untagged + Data(meta)).write(to: clip)

        // A clip nobody opened, then the viewer, whose descriptions name no log profile and must not erase the tag.
        let tags = PreviewMedia.CameraLogTags()
        #expect(await tags.inspect([clip]) == [clip])
        #expect(tags.profile(for: clip) == .some(.slog3Cine))
        let descriptions = try await Self.descriptions(clip)
        #expect(!tags.record(await tags.tag(of: clip, descriptions: descriptions), for: clip))
        #expect(tags.profile(for: clip) == .some(.slog3Cine))
        // The viewer is first to see it.
        let viewer = PreviewMedia.CameraLogTags()
        #expect(await viewer.tag(of: clip, descriptions: descriptions) == tags.record(for: clip))
        #expect(PreviewMedia.defaultInput(for: clip, inherited: nil, detected: tags.profile(for: clip)) == .slog3Cine)
        #expect(PreviewMedia.defaultInput(for: clip, inherited: .display, detected: tags.profile(for: clip)) == .display)

        // "No tag", saved by a version that could not read Sony files, is read again. A current record is not.
        var old = PreviewMedia.CameraLogTags.Record(profile: nil, revision: UnifyFileFingerprint.resolved(clip))
        let current = PreviewMedia.CameraLogTags()
        current.seed(old, for: clip)
        #expect(await current.inspect([clip]).isEmpty)
        old.detector = nil
        let upgraded = PreviewMedia.CameraLogTags()
        upgraded.seed(try JSONDecoder().decode(PreviewMedia.CameraLogTags.Record.self, from: JSONEncoder().encode(old)), for: clip)
        #expect(await upgraded.inspect([clip]) == [clip])
        #expect(upgraded.profile(for: clip) == .some(.slog3Cine))

        // Replaced by a copy that lost its metadata: no tag, until the camera's XML arrives beside it, or goes.
        // A new launch, which has only the cache on disk, must see each change too.
        let cache = AnalysisCache(directory: folder.appending(path: "cache", directoryHint: .isDirectory))
        func expect(_ profile: InputProfile?) async throws -> AnalysisCache.Stats {
            #expect(await tags.inspect([clip]) == [clip])
            #expect(tags.profile(for: clip) == .some(profile))
            #expect(await tags.inspect([clip]).isEmpty)
            for _ in 1...2 {
                let launched = PreviewMedia.CameraLogTags()
                await launched.inspect([clip], cache: cache, readOnly: false)
                #expect(launched.record(for: clip) == tags.record(for: clip))
            }
            return try cache.stats()
        }
        try untagged.write(to: clip)
        let without = try await expect(nil)
        try Data(xml).write(to: sidecar)
        let with = try await expect(.slog3Cine)
        // The stale answer is replaced, not kept beside the new one.
        #expect(without.entries == 1 && with.entries == 1 && with.bytes != without.bytes)
        try FileManager.default.removeItem(at: sidecar)
        #expect(try await expect(nil).entries == 1)
    }

    private static func descriptions(_ url: URL) async throws -> [CMFormatDescription] {
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("No video track in \(url.lastPathComponent).")
        }
        return try await track.load(.formatDescriptions)
    }

    /// A 64x36, ten-frame ProRes 422 QuickTime clip. Apple Log is tagged the way a camera pipeline tags it: on the
    /// source pixel buffers, which the encoder carries into the track's format description. QuickTime keeps the
    /// tag; MPEG-4 (.mp4) drops it on macOS 26, so the fixture is a .mov.
    static func writeClip(to url: URL, appleLog: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 64, AVVideoHeightKey: 36,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LuttyError.message("Could not start the writer.") }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        for index in 0..<10 {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? LuttyError.message("The writer stalled at frame \(index).")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            var created: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
            guard let buffer = created else { throw LuttyError.message("Could not allocate frame \(index).") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0x60, CVPixelBufferGetDataSize(buffer)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if appleLog, #available(macOS 14.2, *) {
                CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey,
                                      kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                      kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                      kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                      kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10)) else {
                throw writer.error ?? LuttyError.message("Could not append frame \(index).")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? LuttyError.message("The writer did not finish.") }
    }
}
