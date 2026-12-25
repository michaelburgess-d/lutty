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
    // Nobody is in it, so the crop goes where the eye does. On a plain picture that is the middle, give or take a pixel.
    #expect(set.crop.size == CGSize(width: 80, height: 100) && abs(set.crop.minX - 60) <= 2 && set.crop.minY == 0)
    #expect(!set.croppedAroundPeople)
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

    // Instagram fixed-frame photo presets default to Fill Frame and frame around people when uncropped.
    for id in ["instagram-feed", "instagram-portrait", "instagram-square", "instagram-story"] {
        #expect(ExportPresetCatalog.defaultsToFillFrameForPhoto(id), "\(id)")
    }
    for id in ["instagram-reel", "web-2048", "original", "print-4x6", "youtube-1080p", "user:custom"] {
        #expect(!ExportPresetCatalog.defaultsToFillFrameForPhoto(id), "\(id)")
    }

    let edgeFace = CGRect(x: 0.06, y: 0.44, width: 0.08, height: 0.14)
    let cues = FrameCues(faces: [edgeFace])
    let head = try #require(cues.heads.first)
    let subjects = CropSubjects(cues, geometry: PictureGeometry(), size: CGSize(width: 200, height: 100))

    for preset in ["instagram-feed", "instagram-portrait", "instagram-square", "instagram-story"] {
        let peoplePlan = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                                         preset: preset, aspect: "set", cropSubjects: subjects)
        #expect(peoplePlan.croppedAroundPeople, "\(preset)")
        #expect(!peoplePlan.padsPicture, "\(preset)")
        #expect(peoplePlan.normalizedCrop.insetBy(dx: -1e-6, dy: -1e-6).contains(head), "\(preset) cut the head")
        #expect(peoplePlan.crop.minX < 20, "\(preset) stayed at centre instead of shifting to the subject")
    }

    // A straightened photo whose rectangle is the default inscribed rectangle still gets the people crop.
    var straightened = Grade()
    straightened.geometry.straighten = 4
    straightened.cropRectangle = straightened.normalizedCrop(for: CGSize(width: 200, height: 100))
    let straightSubjects = CropSubjects(cues, geometry: straightened.geometry, size: CGSize(width: 200, height: 100))
    let straightPlan = try await ProductionExport.plan(source: source, grade: straightened, destination: jpeg,
                                                       preset: "instagram-feed", aspect: "set", cropSubjects: straightSubjects)
    #expect(straightPlan.croppedAroundPeople)
    #expect(!straightPlan.padsPicture)

    // A named-ratio crop with no explicit rectangle still wins over the people crop.
    var namedCrop = Grade()
    namedCrop.crop = .square
    let namedPlan = try await ProductionExport.plan(source: source, grade: namedCrop, destination: jpeg,
                                                    preset: "instagram-feed", aspect: "set", cropSubjects: subjects)
    #expect(!namedPlan.croppedAroundPeople)
    #expect(namedPlan.crop == CGRect(x: 60, y: 0, width: 80, height: 100))

    // A 0.3% shape difference between detection thumbnail and developed RAW still trims to cover the frame without bars.
    let rawConfig = try ProductionExport.Configuration(source: source, preset: "instagram-feed", settings: [:])
    let slightlyWider = CropSubjects(cues, geometry: PictureGeometry(), size: CGSize(width: 2006, height: 1000))
    let driftPlan = try rawConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 2000, height: 1000),
                                          grade: grade, aspect: "set", ext: "jpg", cropSubjects: slightlyWider)
    #expect(!driftPlan.padsPicture)
    #expect(driftPlan.croppedAroundPeople)

    // When the photo already matches the frame, nothing is cut off so it never claims "cropped around people".
    let already4x5 = CropSubjects(cues, geometry: PictureGeometry(), size: CGSize(width: 800, height: 1000))
    let sameShapePlan = try rawConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 800, height: 1000),
                                              grade: grade, aspect: "set", ext: "jpg", cropSubjects: already4x5)
    #expect(!sameShapePlan.croppedAroundPeople)
    #expect(!sameShapePlan.padsPicture)

    // A chosen Fit Whole Picture survives switching to an Instagram photo preset until Reset turns automatic framing back on.
    var framingState = ExportFramingState()
    framingState.updateForPreset("instagram-feed", isVideo: false)
    #expect(framingState.aspect == "set" && framingState.isAutomatic)
    framingState.updateForPreset("youtube-1080p", isVideo: true)
    #expect(framingState.aspect == "keep" && framingState.isAutomatic)
    framingState.choose(aspect: "keep")
    framingState.updateForPreset("instagram-feed", isVideo: false)
    #expect(framingState.aspect == "keep" && !framingState.isAutomatic)
    framingState.reset(for: "instagram-feed", isVideo: false)
    #expect(framingState.aspect == "set" && framingState.isAutomatic)

    // A saved crop variant for that shape still wins over the people crop.
    var withVariant = Grade()
    withVariant.cropVariants["4:5"] = CGRect(x: 0.6, y: 0, width: 0.4, height: 1)
    let savedPlan = try await ProductionExport.plan(source: source, grade: withVariant, destination: jpeg,
                                                    preset: "instagram-feed", aspect: "set", cropSubjects: subjects)
    #expect(savedPlan.crop == CGRect(x: 120, y: 0, width: 80, height: 100))
    #expect(!savedPlan.croppedAroundPeople)

    // A manual crop still wins over the people crop, trimmed around its centre as before.
    var withManual = Grade()
    withManual.cropRectangle = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    let manualPlan = try await ProductionExport.plan(source: source, grade: withManual, destination: jpeg,
                                                     preset: "instagram-feed", aspect: "set", cropSubjects: subjects)
    #expect(manualPlan.crop == CGRect(x: 110, y: 0, width: 80, height: 100))
    #expect(!manualPlan.croppedAroundPeople)

    // Non-Instagram presets stay centre-trimmed.
    let nonInstagramPlan = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                                           preset: "custom-photo", aspect: "set",
                                                           settings: ["aspect": "4:5"], cropSubjects: subjects)
    #expect(nonInstagramPlan.crop == CGRect(x: 60, y: 0, width: 80, height: 100))
    #expect(!nonInstagramPlan.croppedAroundPeople)

    // Explicit `keep` still keeps the whole picture with bars.
    let keepPeople = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                                     preset: "instagram-feed", aspect: "keep", cropSubjects: subjects)
    #expect(keepPeople.crop == CGRect(x: 0, y: 0, width: 200, height: 100))
    #expect(keepPeople.padsPicture)
    #expect(!keepPeople.croppedAroundPeople)

    #expect(ExportSummary.framingNote(picture: 2, output: 0.8, crops: true, fill: .color, aroundPeople: true)?
        .contains("around people") == true)

    // A photo without people crops around centre/saliency and never claims "around people".
    let emptySubjects = CropSubjects(FrameCues.none, geometry: PictureGeometry(), size: CGSize(width: 200, height: 100))
    let noPeoplePlan = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                                       preset: "instagram-feed", aspect: "set", cropSubjects: emptySubjects)
    #expect(!noPeoplePlan.croppedAroundPeople)
    #expect(!noPeoplePlan.padsPicture)
    #expect(noPeoplePlan.crop == CGRect(x: 60, y: 0, width: 80, height: 100))
    let noPeopleNote = try #require(ExportSummary.framingNote(
        picture: 2, output: 0.8, crops: true, fill: .color, aroundPeople: noPeoplePlan.croppedAroundPeople
    ))
    #expect(!noPeopleNote.contains("around people") && noPeopleNote.contains("Crops the edges"))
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

    // An MP4 keeps its place in user data that AVFoundation doesn't report: ffmpeg's `loci`, with a plain or a UTF-16
    // name, or QuickTime's `©xyz`.
    let place: [UInt8] = [0] + [0xFF85_94A3, 0x0025_C65F, 0].flatMap { bigEndian($0) } + Array("earth\0\0".utf8)
    let mp4 = directory.appending(path: "plain.mp4")
    try await writeTestVideo(to: mp4, width: 64, height: 36, frameRate: .rate24, frameCount: 4)
    for (name, box) in [
        ("loci", ("loci", [0, 0, 0, 0, 0, 0] + Array("Home\0".utf8) + place)),
        ("utf16", ("loci", [0, 0, 0, 0, 0, 0, 0xFE, 0xFF, 0x01, 0x00, 0, 0] + place)),
        ("xyz", ("\u{A9}xyz", [0, 18, 0x15, 0xC7] + Array("+37.7749-122.4194/".utf8))),
        ("damaged", ("loci", [0, 0, 0, 0, 0, 0] + Array("Home".utf8))),
    ] {
        let tagged = directory.appending(path: "\(name).mp4")
        try addUserData(box.0, box.1, to: mp4, as: tagged)
        #expect(try await !movieHasLocation(tagged), "AVFoundation reports \(name) by itself now")
        let read = try await MediaMetadataReader.read(tagged)
        guard name != "damaged" else {
            #expect(read.latitude == nil && read.longitude == nil)
            continue
        }
        let latitude = try #require(read.latitude), longitude = try #require(read.longitude)
        #expect(abs(latitude - 37.7749) < 0.0001 && abs(longitude + 122.4194) < 0.0001)
        for asked in [true, false] {
            let destination = directory.appending(path: "\(name)-\(asked).mp4")
            try await ProductionExport.run(source: tagged, grade: Grade(), destination: destination, preset: "custom",
                                           aspect: "keep", includeLocation: asked, settings: [:])
            #expect(try await movieHasLocation(destination) == asked, "\(name)")
            let written = try await MediaMetadataReader.read(destination)
            #expect((written.latitude != nil) == asked, "\(name)")
        }
    }
}

private func bigEndian(_ value: UInt32) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian) { Array($0) }
}

/// Copies an MP4 with one more box in the movie's user data. The longer `moov` box goes at the end, so that the frames
/// stay where it says they are.
private func addUserData(_ type: String, _ payload: [UInt8], to source: URL, as destination: URL) throws {
    func box(_ type: String, _ payload: [UInt8]) throws -> [UInt8] {
        bigEndian(UInt32(payload.count + 8)) + [UInt8](try #require(type.data(using: .isoLatin1))) + payload
    }
    var bytes = [UInt8](try Data(contentsOf: source))
    var offset = 0
    var movie: Range<Int>?
    while movie == nil, offset + 8 <= bytes.count {
        func integer(_ range: Range<Int>) -> Int { bytes[range].reduce(0) { $0 << 8 | Int($1) } }
        var size = integer(offset..<offset + 4)
        // A size of 1 says that the real one follows in 64 bits.
        if size == 1 { size = integer(offset + 8..<offset + 16) }
        try #require(size >= 8 && offset + size <= bytes.count)
        if bytes[offset + 4..<offset + 8].elementsEqual("moov".utf8) { movie = offset + 8..<offset + size }
        offset += size
    }
    let old = try #require(movie)
    let longer = try box("moov", Array(bytes[old]) + box("udta", box(type, payload)))
    bytes.replaceSubrange(old.lowerBound - 4..<old.lowerBound, with: "free".utf8)
    try Data(bytes + longer).write(to: destination)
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
