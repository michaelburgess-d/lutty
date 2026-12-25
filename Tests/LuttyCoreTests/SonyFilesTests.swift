import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SonyFilesTests {
    // MARK: Clip information

    @Test func clipInfoComesFromTheXMLAndTheFirstFrame() async throws {
        let marks = [(75, "_ShotMark2"), (50, "_ShotMark1"), (9999, "_ShotMark1"), (100, "_RecEnd")]
        let xml = SonyFixture.xml(marks: marks, look: "../../My Look.cube")
        let file = try TemporaryFile("mp4", SonyFixture.Clip(xml: xml, look: SonyFixture.look()).bytes)
        let info = try #require(try await SonyClipInfo.read(file.url))
        #expect(info.gamma == "s-log3-cine")
        #expect(info.gamut == "s-gamut3-cine")
        #expect(info.logProfile == .slog3Cine)
        #expect(info.colourSource == .embeddedXML)
        #expect(!info.hasConflictingColour)
        #expect(info.pictureProfile == "S-Log3 / S-Gamut3.Cine")
        #expect(info.manufacturer == "Sony")
        #expect(info.model == "ILCE-7CM2")
        #expect(info.lens == "FE 35mm F1.8")
        #expect(info.iso == 800)
        #expect(info.shutterSeconds == 1.0 / 101)
        #expect(abs(try #require(info.aperture) - 1.8) < 0.05)
        #expect(abs(try #require(info.focalLengthMillimetres) - 85) < 0.001)
        #expect(info.whiteBalanceKelvin == 4000)
        #expect(info.captureFrameRate == 25)
        #expect(info.formatFrameRate == 25)
        #expect(info.frameCount == 250)
        // Automatic marks and a mark past the end are left out.
        #expect(info.shotMarks == [SonyShotMark(number: 1, frame: 50, time: 2), SonyShotMark(number: 2, frame: 75, time: 3)])
        #expect(info.hasGyro)
        #expect(info.lookFile == "My Look.cube")
        #expect(info.hasEmbeddedLook)

        let stored = try JSONEncoder().encode(info)
        #expect(try JSONDecoder().decode(SonyClipInfo.self, from: stored) == info)
        let text = String(decoding: stored, as: UTF8.self)
        #expect(!text.contains("1234567") && !text.contains("SECRET"), "serial numbers are never kept")

        // Marks count recorded frames, so slow motion does not move them.
        let slowXML = SonyFixture.xml(capture: "119.88p", format: "23.98p", marks: [(120, "_ShotMark1")], gyro: "none")
        let slowFile = try TemporaryFile("mp4", SonyFixture.Clip(xml: slowXML).bytes)
        let slow = try #require(try await SonyClipInfo.read(slowFile.url))
        #expect(slow.captureFrameRate == 120 / 1.001)
        #expect(slow.formatFrameRate == 24 / 1.001)
        #expect(abs(try #require(slow.recordedSpeed) - 0.2) < 1e-9)
        let mark = try #require(slow.shotMarks.first)
        #expect(slow.shotMarks.count == 1 && abs(mark.time - 5.005) < 0.0001)
        #expect(!slow.hasGyro, "the XML says none was recorded")
    }

    /// Suggested moments, in clips made up in code. No real clip with a Shot Mark was at hand.
    @Test func readingAgainAddsNothing() throws {
        func clip(_ marks: [(Int, String)]) throws -> TemporaryFile {
            try TemporaryFile("mp4", SonyFixture.Clip(xml: SonyFixture.xml(marks: marks)).bytes)
        }
        let marks = [(100, "_ShotMark1"), (125, "_ShotMark2"), (249, "_ShotMark1")], file = try clip(marks)
        let first = ShotMarkMoments.suggestions(for: file.url)
        #expect(first.map(\.sourceTime.seconds) == [4, 5, 9.96])
        #expect(first.map(\.label) == ["Shot Mark 1", "Shot Mark 2", "Shot Mark 1"])
        #expect(first.map(\.sourceStart.seconds) == [2, 3, 7.96] && first.map(\.sourceEnd.seconds) == [7, 8, 10])
        #expect(first.allSatisfy { $0.state == .suggested && $0.origin == .user && $0.reasons == [.manual] })
        #expect(Set(first.map(\.id)).count == 3)
        #expect(ShotMarkMoments.suggestions(for: try clip([]).url).isEmpty)
        // A copy under another name gives the same moments.
        let copy = try clip(marks)
        #expect(ShotMarkMoments.suggestions(for: copy.url) == first)

        var committed = ClipMoments()
        try committed.upsert(first[0].withState(.dismissed))
        // The dismissed mark stays away. The next one shows, although most of it overlaps the first.
        #expect(ClipMoments.resolve(committed: committed, suggested: first).map(\.id) == [first[1].id, first[2].id])
        // What Lutty finds by itself at the dismissed place stays away too.
        let detected = try Moment(sourceTime: first[0].sourceTime, sourceStart: first[0].sourceStart, sourceEnd: first[0].sourceEnd,
                                  origin: .auto, score: 0.5, reasons: [.motion], state: .suggested)
        #expect(ClipMoments.resolve(committed: committed, suggested: [detected]).isEmpty)
        try committed.upsert(first[1].withState(.kept))
        let stored = try JSONDecoder().decode(ClipMoments.self, from: JSONEncoder().encode(committed))
        let resolved = ClipMoments.resolve(committed: stored, suggested: first)
        #expect(resolved.map(\.id) == [first[1].id, first[2].id] && resolved.map(\.state) == [.kept, .suggested])

        // Marks in footage that was cut away are left out.
        var timeline = TimelineEdits()
        let duration = CMTime(value: 10, timescale: 1), start = CMTime(value: 9, timescale: 1)
        let cut = timeline.keepOnly(sourceRanges: [start..<duration], sourceDuration: duration)
        #expect(cut)
        let left = ShotMarkMoments.suggestions(for: file.url, timeline: timeline)
        #expect(left.map(\.sourceTime.seconds) == [9.96] && left.first?.sourceStart.seconds == 9)

        // Clips without sound or with completely silent audio signals are judged on picture alone (matching audio == nil),
        // while clips with real quiet sound keep the blended audio+visual scoring.
        let bins = 40
        var motion = [Float](repeating: 0.1, count: bins)
        var saliency = [Float](repeating: 0.1, count: bins)
        let instability = [Float](repeating: 0.2, count: bins)
        for index in 12..<20 {
            motion[index] = 0.85
            saliency[index] = 0.90
        }
        let visual = MomentVisualSignals(
            duration: 20,
            binDuration: 0.5,
            cameraInstability: instability,
            subjectMotion: motion,
            facePresence: [Float](repeating: 0, count: bins),
            saliency: saliency
        )
        let pictureOnly = MomentDetector.detect(signals: MomentSignalBundle(duration: 20, binDuration: 0.5, audio: nil, visual: visual))
        let silentSignals = MomentAudioSignals.silent(duration: 20, binDuration: 0.5)
        let withSilentAudio = MomentDetector.detect(signals: MomentSignalBundle(duration: 20, binDuration: 0.5, audio: silentSignals, visual: visual))
        #expect(!pictureOnly.suggested.isEmpty)
        #expect(withSilentAudio.suggested == pictureOnly.suggested)
        #expect(withSilentAudio.interest == pictureOnly.interest)

        // Real quiet sound (non-zero novelty) still uses the combined audio+visual branch, reducing the picture-only peak.
        var quietNovelty = [Float](repeating: 0, count: bins)
        quietNovelty[0] = 0.05
        let quietAudio = MomentAudioSignals(
            duration: 20,
            binDuration: 0.5,
            loudnessNovelty: quietNovelty,
            speech: [Float](repeating: 0, count: bins),
            laughter: [Float](repeating: 0, count: bins),
            shout: [Float](repeating: 0, count: bins),
            noisePenalty: [Float](repeating: 0, count: bins)
        )
        let quietScores = MomentDetector.scoreBins(signals: MomentSignalBundle(duration: 20, binDuration: 0.5, audio: quietAudio, visual: visual)).scores
        let pictureScores = MomentDetector.scoreBins(signals: MomentSignalBundle(duration: 20, binDuration: 0.5, audio: nil, visual: visual)).scores
        #expect(quietScores[15] < pictureScores[15] - 0.05)
    }

    /// The clip's own XML, then its first frame, then the XML beside it. Anything less certain is not log.
    @Test func coloursAreFoundInOrder() async throws {
        let pairs: [(gamma: String, gamut: String, profile: InputProfile?)] = [
            ("s-log3-cine", "s-gamut3-cine", .slog3Cine), ("S-Log3", "S-Gamut3", .slog3Gamut3),
            ("s-log3-cine", "s-gamut3", nil), ("s-log2", "s-gamut", nil), ("rec709", "rec709", nil), ("hlg-slog3ootf", "rec2020", nil),
        ]
        for (gamma, gamut, profile) in pairs {
            let file = try TemporaryFile("mp4", SonyFixture.Clip(xml: SonyFixture.xml(gamma: gamma, gamut: gamut), frames: []).bytes)
            #expect(try await SonyClipInfo.read(file.url)?.logProfile == profile, "\(gamma) \(gamut)")
            let tag = try await SonyLogTag.read(file.url)
            #expect(tag.profile == profile, "\(gamma) \(gamut)")
            // A clip that says it is Rec.709 is not looked up elsewhere.
            if gamma == "rec709" { #expect(!tag.usesSidecar) }
        }

        // The first frame, when the XML is gone.
        let stripped = SonyFixture.Clip(xml: nil, frames: [SonyFixture.frame(gamma: SonyFixture.slog3, gamut: SonyFixture.sgamut3)])
        var file = try TemporaryFile("mp4", stripped.bytes)
        #expect(try await SonyClipInfo.read(file.url)?.colourSource == .firstFrame)
        #expect(try await SonyLogTag.read(file.url).profile == .slog3Gamut3)

        // The XML wins, and the disagreement shows.
        let frame = SonyFixture.frame(gamma: SonyFixture.rec709Gamma, gamut: SonyFixture.rec709Gamut)
        file = try TemporaryFile("mp4", SonyFixture.Clip(frames: [frame]).bytes)
        let info = try #require(try await SonyClipInfo.read(file.url))
        #expect(info.logProfile == .slog3Cine)
        #expect(info.hasConflictingColour)

        // The XML beside a clip that says nothing itself.
        let folder = try TemporaryFolder()
        let clip = folder.url.appending(path: "C0001.MP4"), sidecar = folder.url.appending(path: "C0001M01.XML")
        try Data(SonyFixture.Clip(brand: "mp42", xml: nil, frames: [], videoFrames: 250).bytes).write(to: clip)
        #expect(try await SonyClipInfo.read(clip) == nil)
        try Data(SonyFixture.xml(frames: 250)).write(to: sidecar)
        #expect(try await SonyLogTag.read(clip).profile == .slog3Cine)
        #expect(try await SonyClipInfo.read(clip)?.colourSource == .sidecar)
        // The same name from another card.
        for other in [SonyFixture.xml(frames: 300), SonyFixture.xml(frames: 250, format: "50p")] {
            try Data(other).write(to: sidecar)
            #expect(try await SonyLogTag.read(clip).profile == nil)
        }

        // Full range without a tag is only a hint.
        let bare = try TemporaryFile("mp4", SonyFixture.Clip(xml: nil, frames: []).bytes)
        let hint = try #require(try await SonyClipInfo.read(bare.url))
        func description(_ extensions: [CFString: Any]) throws -> CMFormatDescription {
            var result: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: 64, height: 36,
                                           extensions: extensions as CFDictionary, formatDescriptionOut: &result)
            return try #require(result)
        }
        #expect(hint.looksLikeUntaggedLog([try description([kCMFormatDescriptionExtension_FullRangeVideo: true])]))
        #expect(hint.logProfile == nil)
        #expect(try await SonyLogTag.read(bare.url).profile == nil)
        #expect(!hint.looksLikeUntaggedLog([try description([:])]))
        #expect(!hint.looksLikeUntaggedLog([try description([
            kCMFormatDescriptionExtension_FullRangeVideo: true,
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
        ])]))
    }

    // MARK: Frames

    @Test(arguments: [false, true]) func everyFrameIsReadInOrder(largeOffsets: Bool) async throws {
        // Seven samples of different sizes in chunks of three, three and one.
        let frames = (1...7).map { SonyFixture.frame(gyroSamples: $0, size: 600 + $0 * 20) }
        let clip = SonyFixture.Clip(frames: frames, samplesPerChunk: 3, largeOffsets: largeOffsets)
        let file = try TemporaryFile("mp4", clip.bytes)
        let seen = Seen()
        let hadTrack = try await SonyFrameMetadataReader.forEachFrame(of: file.url) { index, frame in
            seen.append(index, frame[0xE43B]?.u32(0) ?? 0)
            #expect(frame[0x8114] == nil)
            return true
        }
        #expect(hadTrack)
        #expect(seen.values.map(\.0) == Array(0..<7))
        #expect(seen.values.map(\.1) == Array(1...7))

        let stopped = Seen()
        try await SonyFrameMetadataReader.forEachFrame(of: file.url) { index, _ in stopped.append(index, 0); return index < 2 }
        #expect(stopped.values.count == 3)
        let none = try TemporaryFile("mp4", SonyFixture.Clip(frames: []).bytes)
        let hadNone = try await SonyFrameMetadataReader.forEachFrame(of: none.url) { _, _ in true }
        #expect(!hadNone)
    }

    // MARK: Damaged and hostile files

    @Test func damagedClipsNeverTrap() throws {
        let clip = SonyFixture.Clip(frames: [SonyFixture.frame(size: 0)], look: [UInt8](1...16), videoFrames: 250).bytes
        for length in 0..<clip.count { exercise(Array(clip[0..<length])) }
        // Every length, count and offset set to its extremes in turn.
        for offset in 0..<clip.count {
            for value: UInt8 in [0, 1, 0x7F, 0xFF] {
                var bytes = clip
                bytes[offset] = value
                exercise(bytes)
            }
        }
        for offset in stride(from: 0, to: clip.count - 8, by: 4) {
            var bytes = clip
            bytes.replaceSubrange(offset..<offset + 4, with: [0xFF, 0xFF, 0xFF, 0xFF])
            exercise(bytes)
        }

        // A false sample count ends with the file.
        var endless = SonyFixture.Clip(frames: [SonyFixture.frame(), SonyFixture.frame()], samplesPerChunk: 1).bytes
        for (table, count) in [("stsz", 8), ("stsc", 12)] {
            let start = try #require(Data(endless).range(of: Data(table.utf8))).upperBound + count
            endless.replaceSubrange(start..<start + 4, with: [0xFF, 0xFF, 0xFF, 0xFF])
        }
        let source = SonyByteSource(endless)
        let track = try #require(try SonyMP4(source)?.frameMetadataTrack())
        var count = 0
        try track.forEachRange { _, range in
            guard try source.prefix(of: range, count: 64) != nil else { return false }
            count += 1
            return true
        }
        #expect(count < 8)

        // XML that is cut, too long, wrapped in something else or able to load more is refused.
        #expect(SonyClipXML(SonyFixture.xml()) != nil)
        #expect(SonyClipXML(SonyFixture.xml(prologue: #"<!DOCTYPE x [<!ENTITY a "b">]>"#)) == nil)
        #expect(SonyClipXML(Array("<Other></NonRealTimeMeta>".utf8)) == nil)
        #expect(SonyClipXML(Array("<a><NonRealTimeMeta></NonRealTimeMeta></a>".utf8)) == nil)
        #expect(SonyClipXML(Array(SonyFixture.xml().prefix(300))) == nil)
        #expect(SonyClipXML([UInt8](repeating: 0x20, count: SonyClipXML.maximumLength + 1)) == nil)

        let look = SonyFixture.look(size: 2)
        #expect(SonyEmbeddedLook(item: look) != nil)
        #expect(SonyEmbeddedLook(item: Array(look.dropLast(4))) == nil)
        #expect(SonyEmbeddedLook(item: SonyFixture.look(size: 2) { _ in .nan }) == nil)
        #expect(SonyEmbeddedLook(item: SonyFixture.look(size: 2) { _ in 1e30 }) == nil)
        // Its headers and name come first and its table last. Between them it is empty.
        for offset in Array(0..<0x160) + Array(look.count - 96..<look.count) {
            var bytes = look
            bytes[offset] ^= 0xFF
            _ = SonyEmbeddedLook(item: bytes)
        }
    }

    private func exercise(_ bytes: [UInt8]) {
        #expect(throws: Never.self) {
            let source = SonyByteSource(bytes, limit: 1 << 20)
            guard let movie = try SonyMP4(source) else { return }
            _ = try movie.firstFrame()?.colour
            _ = try movie.videoTiming()
            _ = try movie.comment()
            _ = try movie.item(named: SonyEmbeddedLook.itemName, limit: 1 << 16)
        }
    }

    // MARK: Raw

    @Test func missingOrFalseRawFieldsReadAsNil() throws {
        func raw(_ bytes: [UInt8]) throws -> SonyRawFile? { try SonyRawFile(SonyByteSource(bytes, limit: 1 << 20)) }
        #expect(try raw(SonyFixture.raw(focus: nil))?.focus == nil)
        #expect(try raw(SonyFixture.raw(focus: [7008, 4672, 9000, 10]))?.focus == nil)
        #expect(try raw(SonyFixture.raw(focus: [0, 0, 0, 0]))?.focus == nil)
        #expect(try raw(SonyFixture.raw(frame: SonyFixture.hex("4000 4900 0000")))?.focus?.frame == nil)
        #expect(try raw(SonyFixture.raw(jpeg: SonyFixture.hex("0000 0102")))?.fullSizeJPEGSize == nil)
        #expect(try raw(SonyFixture.raw(jpegLength: 1 << 20))?.fullSizeJPEGSize == nil)
        #expect(try raw(SonyFixture.raw(make: "Acme")) == nil)
        let bytes = SonyFixture.raw()
        for length in 0..<bytes.count { _ = try raw(Array(bytes[0..<length])) }
        for offset in 0..<1300 {
            var damaged = bytes
            damaged[offset] = 0xFF
            _ = try raw(damaged)
        }
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(Int, Int)] = []
    var values: [(Int, Int)] { lock.withLock { stored } }
    func append(_ index: Int, _ value: Int) { lock.withLock { stored.append((index, value)) } }
}

private final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "lutty-sony-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

private final class TemporaryFile {
    private let folder: TemporaryFolder
    let url: URL

    init(_ pathExtension: String, _ bytes: [UInt8]) throws {
        folder = try TemporaryFolder()
        url = folder.url.appending(path: "clip.\(pathExtension)")
        try Data(bytes).write(to: url)
    }
}
