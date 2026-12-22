import CoreGraphics
import CoreMedia
import Foundation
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
    }

    @Test func slowMotionMarksAreInSourceTime() async throws {
        let xml = SonyFixture.xml(capture: "119.88p", format: "23.98p", marks: [(120, "_ShotMark1")], gyro: "none")
        let file = try TemporaryFile("mp4", SonyFixture.Clip(xml: xml).bytes)
        let info = try #require(try await SonyClipInfo.read(file.url))
        #expect(info.captureFrameRate == 120 / 1.001)
        #expect(info.formatFrameRate == 24 / 1.001)
        #expect(abs(try #require(info.recordedSpeed) - 0.2) < 1e-9)
        #expect(abs(info.shotMarks[0].time - 5.005) < 0.0001)
        #expect(!info.hasGyro, "the XML says none was recorded")
    }

    @Test(arguments: [
        ("s-log3-cine", "s-gamut3-cine", InputProfile.slog3Cine), ("S-Log3", "S-Gamut3", .slog3Gamut3),
        ("s-log3-cine", "s-gamut3", nil), ("s-log2", "s-gamut", nil), ("rec709", "rec709", nil),
        ("hlg-slog3ootf", "rec2020", nil),
    ])
    func onlyExactPairsAreLog(gamma: String, gamut: String, profile: InputProfile?) async throws {
        let clip = SonyFixture.Clip(xml: SonyFixture.xml(gamma: gamma, gamut: gamut), frames: [])
        let file = try TemporaryFile("mp4", clip.bytes)
        #expect(try await SonyClipInfo.read(file.url)?.logProfile == profile)
        #expect(try await SonyLogTag.read(file.url).profile == profile)
    }

    @Test func coloursAreFoundInOrder() async throws {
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

        // A Rec.709 clip never looks further.
        let plain = SonyFixture.Clip(xml: SonyFixture.xml(gamma: "rec709", gamut: "rec709"))
        file = try TemporaryFile("mp4", plain.bytes)
        #expect(try await SonyLogTag.read(file.url).profile == nil)
        #expect(try await SonyLogTag.read(file.url).usesSidecar == false)
    }

    @Test func aSidecarCountsOnlyForItsOwnMovie() async throws {
        let bare = SonyFixture.Clip(brand: "mp42", xml: nil, frames: [], videoFrames: 250).bytes
        let folder = try TemporaryFolder()
        let clip = folder.url.appending(path: "C0001.MP4"), sidecar = folder.url.appending(path: "C0001M01.XML")
        try Data(bare).write(to: clip)
        #expect(try await SonyClipInfo.read(clip) == nil)

        try Data(SonyFixture.xml(frames: 250)).write(to: sidecar)
        #expect(try await SonyLogTag.read(clip).profile == .slog3Cine)
        #expect(try await SonyClipInfo.read(clip)?.colourSource == .sidecar)
        // The same name from another card.
        for other in [SonyFixture.xml(frames: 300), SonyFixture.xml(frames: 250, format: "50p")] {
            try Data(other).write(to: sidecar)
            #expect(try await SonyLogTag.read(clip).profile == nil)
        }
    }

    @Test func untaggedFullRangeIsOnlyAHint() async throws {
        let file = try TemporaryFile("mp4", SonyFixture.Clip(xml: nil, frames: []).bytes)
        let info = try #require(try await SonyClipInfo.read(file.url))
        func description(_ extensions: [CFString: Any]) throws -> CMFormatDescription {
            var result: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: 64, height: 36,
                                           extensions: extensions as CFDictionary, formatDescriptionOut: &result)
            return try #require(result)
        }
        let full = try description([kCMFormatDescriptionExtension_FullRangeVideo: true])
        #expect(info.looksLikeUntaggedLog([full]))
        #expect(info.logProfile == nil)
        #expect(try await SonyLogTag.read(file.url).profile == nil)
        #expect(!info.looksLikeUntaggedLog([try description([:])]))
        #expect(!info.looksLikeUntaggedLog([try description([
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

    @Test func aLargeFileCostsAFewKilobytes() throws {
        // A gigabyte of media that must not be touched.
        let clip = SonyFixture.Clip(look: SonyFixture.look(size: 33)).bytes
        let header = Array(clip[0..<20])
        let rest = Array(clip[20...])
        let gap: Int64 = 1 << 30
        let padding = SonyFixture.be(1, 4) + Array("free".utf8) + SonyFixture.be(Int(gap), 8)
        let source = SonyByteSource(size: Int64(clip.count) + gap, limit: 1 << 20) { offset, count in
            (offset..<offset + Int64(count)).map { position in
                if position < 20 { return header[Int(position)] }
                if position < 20 + gap {
                    let index = Int(position - 20)
                    return index < padding.count ? padding[index] : { Issue.record("read inside the padding"); return 0 }()
                }
                return rest[Int(position - 20 - gap)]
            }
        }
        let movie = try #require(try SonyMP4(source))
        #expect(SonyClipXML(try #require(try movie.xml()))?.colour?.logProfile == .slog3Cine)
        #expect(source.bytesRead < 4096)
        #expect(source.readCount < 24)
    }

    @Test func truncatedClipsNeverTrap() throws {
        let clip = SonyFixture.Clip(frames: [SonyFixture.frame(size: 0)], look: SonyFixture.look(size: 2), videoFrames: 250).bytes
        for length in 0..<clip.count {
            exercise(Array(clip[0..<length]))
        }
    }

    @Test func damagedClipsNeverTrap() throws {
        let clip = SonyFixture.Clip(frames: [SonyFixture.frame(size: 0)], look: SonyFixture.look(size: 2), videoFrames: 250).bytes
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
    }

    private func exercise(_ bytes: [UInt8]) {
        #expect(throws: Never.self) {
            let source = SonyByteSource(bytes, limit: 1 << 20)
            guard let movie = try SonyMP4(source) else { return }
            _ = try movie.firstFrame()?.colour
            _ = try movie.videoTiming()
            _ = try movie.item(named: SonyEmbeddedLook.itemName, limit: 1 << 16)
        }
    }

    @Test func aFalseSampleCountEndsWithTheFile() throws {
        var clip = SonyFixture.Clip(frames: [SonyFixture.frame(), SonyFixture.frame()], samplesPerChunk: 1).bytes
        let sizes = try #require(Data(clip).range(of: Data("stsz".utf8))).upperBound
        clip.replaceSubrange(sizes + 8..<sizes + 12, with: [0xFF, 0xFF, 0xFF, 0xFF])
        let groups = try #require(Data(clip).range(of: Data("stsc".utf8))).upperBound
        clip.replaceSubrange(groups + 12..<groups + 16, with: [0xFF, 0xFF, 0xFF, 0xFF])
        let source = SonyByteSource(clip)
        let track = try #require(try SonyMP4(source)?.frameMetadataTrack())
        var count = 0
        try track.forEachRange { _, range in
            guard try source.prefix(of: range, count: 64) != nil else { return false }
            count += 1
            return true
        }
        #expect(count < 8)
    }

    @Test func hostileXMLIsRefused() {
        #expect(SonyClipXML(SonyFixture.xml()) != nil)
        #expect(SonyClipXML(SonyFixture.xml(prologue: #"<!DOCTYPE x [<!ENTITY a "b">]>"#)) == nil)
        #expect(SonyClipXML(Array("<Other></NonRealTimeMeta>".utf8)) == nil)
        #expect(SonyClipXML(Array("<a><NonRealTimeMeta></NonRealTimeMeta></a>".utf8)) == nil)
        #expect(SonyClipXML(Array(SonyFixture.xml().prefix(300))) == nil)
        #expect(SonyClipXML([UInt8](repeating: 0x20, count: SonyClipXML.maximumLength + 1)) == nil)
    }

    @Test func aMissingFileOrFolderIsNotAClip() async throws {
        let folder = try TemporaryFolder()
        #expect(try await SonyClipInfo.read(folder.url) == nil)
        #expect(try await SonyClipInfo.read(folder.url.appending(path: "none.mp4")) == nil)
        #expect(try await SonyEmbeddedLook.read(folder.url.appending(path: "none.mp4")) == nil)
    }

    // MARK: Look

    @Test func theEmbeddedLookBecomesATechnicalLUT() async throws {
        let file = try TemporaryFile("mp4", SonyFixture.Clip(look: SonyFixture.look(name: "../Evening Look.cube")).bytes)
        let look = try #require(try await SonyEmbeddedLook.read(file.url))
        #expect(look.name == "Evening Look")
        #expect(look.suggestedFileName == "Evening Look.cube")
        #expect(look.dimension == 3)
        #expect(look.cube.title == "Evening Look")
        #expect(look.cube.canBeTechnical)
        let value = try #require(look.cube.evaluate(SIMD3(0.25, 0.5, 1)))
        #expect(value == SIMD3(0.75, 0.5, 0))

        // Saved to the user's library it is the same look.
        let saved = try TemporaryFile("cube", Array(look.fileData))
        #expect(try Cube(file: saved.url).contentFingerprint == look.cube.contentFingerprint)

        let plain = try TemporaryFile("mp4", SonyFixture.Clip().bytes)
        #expect(try await SonyEmbeddedLook.read(plain.url) == nil)
    }

    @Test func aDamagedLookIsRefused() {
        let look = SonyFixture.look(size: 2)
        #expect(SonyEmbeddedLook(item: look) != nil)
        #expect(SonyEmbeddedLook(item: Array(look.dropLast(4))) == nil)
        #expect(SonyEmbeddedLook(item: SonyFixture.look(size: 2) { _ in .nan }) == nil)
        #expect(SonyEmbeddedLook(item: SonyFixture.look(size: 2) { _ in 1e30 }) == nil)
        for offset in 0..<look.count {
            var bytes = look
            bytes[offset] ^= 0xFF
            _ = SonyEmbeddedLook(item: bytes)
        }
    }

    // MARK: Raw

    @Test func rawFocusAndFullSizeJPEG() async throws {
        let file = try TemporaryFile("arw", SonyFixture.raw())
        let raw = try #require(try await SonyRawFile.read(file.url))
        #expect(raw.focus?.point == CGPoint(x: 0.25, y: 0.25))
        #expect(raw.focus?.frame == CGSize(width: 64.0 / 7008, height: 73.0 / 4672))
        #expect(raw.creativeLook == "Standard")
        #expect(raw.fullSizeJPEGSize == CGSize(width: 7008, height: 4672))
        #expect(try await SonyRawFile.fullSizeJPEG(of: file.url) == Data(SonyFixture.hex("FFD8 0102 FFD9")))
    }

    @Test(arguments: [(1, 0.25, 0.9), (2, 0.75, 0.9), (3, 0.75, 0.1), (4, 0.25, 0.1),
                      (5, 0.1, 0.75), (6, 0.9, 0.75), (7, 0.9, 0.25), (8, 0.1, 0.25)])
    func focusFollowsOrientation(orientation: Int, x: Double, y: Double) {
        // A point a quarter across and a tenth down, in Vision's lower-left coordinates.
        let focus = SonyRawFile.Focus(point: CGPoint(x: 0.25, y: 0.1), frame: nil)
        let rect = focus.visionRect(orientation: orientation)
        #expect(abs(rect.midX - x) < 1e-9 && abs(rect.midY - y) < 1e-9)
    }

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
