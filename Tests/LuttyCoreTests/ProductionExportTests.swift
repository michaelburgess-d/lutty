import AVFoundation
import CoreImage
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

    // A recording whose sound starts at 0 s but whose first picture arrives at 1/48 s (as in Zoom)
    // must hold that first picture from 0 s until the second picture is due, in both preview and export.
    let delayed = try await makeDelayedStartClip(in: directory)
    let delayedAsset = AVURLAsset(url: delayed, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let rawVideo = try #require(try await delayedAsset.loadTracks(withMediaType: .video).first)
    let rawRange = try await rawVideo.load(.timeRange)
    #expect(abs(rawRange.start.seconds - 1.0 / 48.0) < 0.002)
    let rawSpan = try #require(try await LeadingPicture.span(of: rawVideo))
    #expect(abs(rawSpan.firstStart.seconds - 1.0 / 48.0) < 0.002)
    #expect(abs(rawSpan.firstEnd.seconds - 3.0 / 48.0) < 0.002)

    let lead = CMTime(value: 1, timescale: 48)
    let halfLead = CMTime(value: 1, timescale: 96)
    let secondFrame = CMTime(value: 3, timescale: 48)
    #expect(LeadingPicture.frameTime(for: .zero, firstPicture: lead) == lead)
    #expect(LeadingPicture.frameTime(for: halfLead, firstPicture: lead) == lead)
    #expect(LeadingPicture.frameTime(for: secondFrame, firstPicture: lead) == secondFrame)
    #expect(LeadingPicture.frameTime(for: .zero, firstPicture: nil) == .zero)
    #expect(LeadingPicture.exportTime(for: lead, isFirstPicture: true, startsWithGap: false) == .zero)
    #expect(LeadingPicture.exportTime(for: secondFrame, isFirstPicture: false, startsWithGap: false) == secondFrame)
    #expect(LeadingPicture.exportTime(for: lead, isFirstPicture: true, startsWithGap: true) == lead)

    let engine = GradeEngine()
    func centerRGB(_ image: CIImage) -> (r: UInt8, g: UInt8, b: UInt8) {
        var rgba = [UInt8](repeating: 0, count: 4)
        engine.context.render(
            image,
            toBitmap: &rgba,
            rowBytes: 4,
            bounds: CGRect(x: image.extent.midX, y: image.extent.midY, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
        return (rgba[0], rgba[1], rgba[2])
    }

    let previewAsset = try await LeadingPicture.playbackAsset(from: delayedAsset)
    let previewVideo = try #require(try await previewAsset.loadTracks(withMediaType: .video).first)
    let previewRange = try await previewVideo.load(.timeRange)
    #expect(previewRange.start == .zero)
    let previewTimes = try await frameTimes(of: previewAsset)
    let firstPreviewTime = try #require(previewTimes.first)
    #expect(firstPreviewTime == .zero)
    #expect(previewTimes.count >= 2 && abs(previewTimes[1].seconds - rawSpan.firstEnd.seconds) < 0.001)

    let delayedDuration = try await delayedAsset.load(.duration)
    var trimmedFromZero = Grade()
    let trimSplit = trimmedFromZero.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: delayedDuration)
    let trimSplitID = try #require(trimSplit)
    let didTrimTail = trimmedFromZero.timeline.delete(segmentID: trimSplitID, sourceDuration: delayedDuration.seconds)
    try #require(didTrimTail)
    let trimmedPreview = try await trimmedFromZero.timeline.asset(from: delayedAsset)
    let trimmedPreviewVideo = try #require(try await trimmedPreview.loadTracks(withMediaType: .video).first)
    #expect(try await trimmedPreviewVideo.load(.timeRange).start == .zero)

    var slowed = Grade()
    let soleShot = try #require(slowed.timeline.segments(sourceDuration: delayedDuration).first).id
    let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
    let didSlow = slowed.timeline.setSpeed(
        segmentID: soleShot,
        rate: halfSpeed,
        slowMotionMethod: .nearest,
        sourceDuration: delayedDuration
    )
    try #require(didSlow)
    let frameTimeline = try await VideoFrameTimeline.load(from: delayed)
    let sampledZero = try await frameTimeline.displayedSample(at: .zero)
    #expect(sampledZero.map { abs($0.seconds - 1.0 / 48.0) < 0.002 } == true)
    let retimedSegments = try await frameTimeline.retimedSegments(for: slowed.timeline)
    let retimedZero = try await frameTimeline.retimedFrameWithOwner(at: 0.0, segments: retimedSegments, input: .display)
    #expect(!retimedZero.isGap)
    let retimedZeroPixel = centerRGB(retimedZero.image)
    #expect(retimedZeroPixel.g > 180 && retimedZeroPixel.r < 80 && retimedZeroPixel.b < 80)
    let carrier = try await RetimedPlaybackCarrier(delayed, timeline: slowed.timeline)
    #expect(!carrier.isPictureGap(at: .zero))

    let delayedExportSettings = ["container": "mov", "audioMode": "mono", "audioKbps": "96"]
    for (label, exportGrade, checksSecondFrame) in [
        ("unedited", Grade(), true),
        ("trimmed-from-zero", trimmedFromZero, true),
        ("retimed", slowed, false),
    ] {
        let out = directory.appending(path: "delayed-\(label).mov")
        try await ProductionExport.run(
            source: delayed,
            grade: exportGrade,
            destination: out,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: delayedExportSettings
        )
        let exportedAsset = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let exportedVideo = try #require(try await exportedAsset.loadTracks(withMediaType: .video).first)
        let exportedRange = try await exportedVideo.load(.timeRange)
        #expect(exportedRange.start == .zero, "\(label)")
        let exportedTimes = try await frameTimes(of: exportedAsset)
        let firstExportTime = try #require(exportedTimes.first)
        #expect(firstExportTime == .zero, "\(label)")
        if checksSecondFrame {
            #expect(exportedTimes.count >= 2 && abs(exportedTimes[1].seconds - rawSpan.firstEnd.seconds) < 0.001, "\(label)")
        }
        let firstFrame = try await engine.firstVideoFrame(from: out, input: .display)
        let firstPixel = centerRGB(firstFrame)
        #expect(firstPixel.g > 180 && firstPixel.r < 80 && firstPixel.b < 80, "\(label)")
    }
}

/// Writes a 64×36, 1 s clip with 48 kHz audio from 0 and its first 24 fps video sample at 1/48 s:
/// frame 0 is bright green and frames 1+ are bright red.
private func makeDelayedStartClip(in directory: URL) async throws -> URL {
    let lead = CMTime(value: 1, timescale: 48)
    let duration = CMTime(value: 1, timescale: 1)
    let sampleRate = 48_000.0
    let audioURL = directory.appending(path: "delayed-audio.caf")
    let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Mono))
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    let frameCount = Int(sampleRate)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)))
    buffer.frameLength = buffer.frameCapacity
    let data = try #require(buffer.floatChannelData)
    for frame in 0..<frameCount {
        data[0][frame] = Float(0.2 * sin(2 * .pi * 440 * Double(frame) / sampleRate))
    }
    do {
        let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
        try file.write(from: buffer)
    }

    let videoURL = directory.appending(path: "delayed-video.mp4")
    try await writeTestVideo(to: videoURL, width: 64, height: 36, frameRate: .rate24, frameCount: 24) { index in
        index == 0 ? (24, 232, 24) : (232, 24, 24)
    }

    let composition = AVMutableComposition()
    let videoAsset = AVURLAsset(url: videoURL)
    let videoSource = try #require(try await videoAsset.loadTracks(withMediaType: .video).first)
    let videoTrack = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
    let videoDuration = CMTimeSubtract(duration, lead)
    try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoSource, at: lead)

    let audioAsset = AVURLAsset(url: audioURL)
    let audioSource = try #require(try await audioAsset.loadTracks(withMediaType: .audio).first)
    let audioTrack = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
    try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioSource, at: .zero)

    let output = directory.appending(path: "delayed.mov")
    let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    session.outputURL = output
    session.outputFileType = .mov
    await session.export()
    guard session.status == .completed else {
        throw session.error ?? LuttyError.message("Could not write delayed-start test clip.")
    }
    return output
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
