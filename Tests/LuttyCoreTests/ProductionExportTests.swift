import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func productionStillExportGeometryAndMetadata() async throws {
    let directory = try exportScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "source.jpg")
    let engine = GradeEngine()
    try writePicture(makePicture(width: 200, height: 100) { _, _ in (230, 51, 26) }, to: source, properties: cameraTags())

    let grade = Grade()
    let jpeg = directory.appending(path: "feed.jpg")
    let keep = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                               preset: "instagram-feed", aspect: "keep")
    let set = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                              preset: "instagram-feed", aspect: "set")
    #expect(keep.width == 1080 && keep.height == 1350)
    #expect(keep.crop == CGRect(x: 0, y: 0, width: 200, height: 100))
    #expect(set.crop == CGRect(x: 60, y: 0, width: 80, height: 100))
    try await ProductionExport.run(source: source, grade: grade, destination: jpeg, preset: "instagram-feed",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let jpegProperties = try imageProperties(of: jpeg)
    #expect(jpegProperties[kCGImagePropertyGPSDictionary as String] == nil)
    let padded = try engine.openStill(jpeg)
    var row = [UInt8](repeating: 0, count: 4)
    row.withUnsafeMutableBytes { bytes in
        engine.context.render(padded, toBitmap: bytes.baseAddress!, rowBytes: 4,
                              bounds: CGRect(x: 540, y: 10, width: 1, height: 1),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    #expect(row.prefix(3).allSatisfy { $0 < 5 })

    let tiff = directory.appending(path: "master.tiff")
    try await ProductionExport.run(source: source, grade: grade, destination: tiff, preset: "high-def-image",
                                   aspect: "keep", includeLocation: true, settings: [:])
    let tiffProperties = try imageProperties(of: tiff)
    let tiffTags = tiffProperties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
    let exif = tiffProperties[kCGImagePropertyExifDictionary as String] as? [String: Any]
    let iptc = tiffProperties[kCGImagePropertyIPTCDictionary as String] as? [String: Any]
    #expect(tiffProperties[kCGImagePropertyDepth as String] as? Int == 16)
    #expect(tiffTags?[kCGImagePropertyTIFFCompression as String] as? Int == 8)
    #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:05:12 10:30:00")
    #expect(tiffProperties[kCGImagePropertyGPSDictionary as String] != nil)
    #expect((iptc?[kCGImagePropertyIPTCKeywords as String] as? [String])?.first?.hasPrefix("Lutty | Look=Natural") == true)
    let formats = try ProductionExport.outputExtensions(source: source, preset: "high-def-image")
    #expect(formats == ["tiff", "jpg"])

    await #expect(throws: LuttyError.self) {
        try await ProductionExport.run(source: source, grade: grade, destination: jpeg, preset: "instagram-feed",
                                       aspect: "set", includeLocation: true, settings: [:])
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            == ["feed.jpg", "master.tiff", "source.jpg"])
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func productionMovieExportKeepsAudioAndWholeTimeline() async throws {
    let directory = try exportScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let plain = try await makeAudioClip(in: directory, name: "plain", seconds: 1) { frame, _ in
        0.25 * sin(Float(frame) * (2 * .pi * 440 / 48_000))
    }
    let source = directory.appending(path: "clip.mov")
    try await copyMovie(plain, to: source, addingLocation: "+51.5000-000.1000/")
    let sourceTimes = try await frameTimes(of: AVURLAsset(url: source))
    let cases: [(name: String, preset: String, settings: [String: String], picture: FourCharCode, sound: FourCharCode, includesLocation: Bool)] = [
        ("youtube.mp4", "youtube-1080p", ["codec": "h264"], kCMVideoCodecType_H264, kAudioFormatMPEG4AAC, false),
        ("master.mov", "high-def-video", [:], kCMVideoCodecType_AppleProRes422, kAudioFormatLinearPCM, true),
    ]
    for (name, preset, settings, picture, sound, includesLocation) in cases {
        let destination = directory.appending(path: name)
        let plan = try await ProductionExport.plan(source: source, grade: Grade(), destination: destination,
                                                   preset: preset, aspect: "keep", settings: settings)
        let progress = ExportProgressRecorder()
        try await ProductionExport.run(source: source, grade: Grade(), destination: destination,
                                       preset: preset, aspect: "keep", includeLocation: includesLocation,
                                       settings: settings) { await progress.append($0) }
        let events = await progress.events
        let fractions = events.compactMap { event -> Double? in
            if case let .encoding(fraction) = event { return fraction }
            return nil
        }
        #expect(!fractions.isEmpty)
        #expect(fractions.allSatisfy { (0...1).contains($0) })
        #expect(fractions == fractions.sorted())
        let finished = if case .some(.finalizing) = events.last { true } else { false }
        #expect(finished)
        let asset = AVURLAsset(url: destination)
        let duration = try await asset.load(.duration)
        #expect(abs(duration.seconds - 1) < 0.05)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await video.load(.formatDescriptions).first)
        #expect(format.mediaSubType.rawValue == picture)
        let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries)
        #expect(primaries as? String == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(!plan.regridsFrameRate)
        let times = try await frameTimes(of: asset)
        #expect(times.count == sourceTimes.count)
        #expect(zip(times, sourceTimes).allSatisfy { abs($0.seconds - $1.seconds) < 0.001 })
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        #expect(try await audio.load(.timeRange).duration.seconds > 0.9)
        let soundFormat = try #require(try await audio.load(.formatDescriptions).first)
        #expect(soundFormat.mediaSubType.rawValue == sound)
        let metadata = try await asset.load(.metadata)
        #expect(try await movieHasLocation(destination) == includesLocation, "\(name)")
        #expect(metadata.contains {
            $0.identifier == .quickTimeMetadataCreationDate || $0.identifier == .isoUserDataDate
        })
    }
}

private actor ExportProgressRecorder {
    private(set) var events: [ProductionExport.Progress] = []

    func append(_ event: ProductionExport.Progress) {
        events.append(event)
    }
}

private func exportScratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyExport-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}
