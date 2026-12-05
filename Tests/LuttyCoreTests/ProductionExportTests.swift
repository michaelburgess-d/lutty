import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func productionStillExportGeometryAndMetadata() async throws {
    let directory = try exportScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "source.jpg")
    let engine = GradeEngine()
    let input = CIImage(color: CIColor(red: 0.9, green: 0.2, blue: 0.1))
        .cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
    let image = try #require(engine.context.createCGImage(input, from: input.extent))
    let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL,
                                                               UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:04:03 12:00:00"],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 0.1, kCGImagePropertyGPSLongitudeRef: "W",
        ],
    ] as CFDictionary)
    try #require(CGImageDestinationFinalize(writer))

    let grade = Grade()
    let jpeg = directory.appending(path: "feed.jpg")
    let keep = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                               preset: "instagram-feed", aspect: "keep")
    let set = try await ProductionExport.plan(source: source, grade: grade, destination: jpeg,
                                              preset: "instagram-feed", aspect: "set")
    #expect(keep.width == 1080 && keep.height == 1350)
    #expect(keep.crop == input.extent)
    #expect(set.crop == CGRect(x: 60, y: 0, width: 80, height: 100))
    try await ProductionExport.run(source: source, grade: grade, destination: jpeg, preset: "instagram-feed",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let jpegProperties = try exportImageProperties(jpeg)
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
    let tiffProperties = try exportImageProperties(tiff)
    let tiffTags = tiffProperties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
    let exif = tiffProperties[kCGImagePropertyExifDictionary as String] as? [String: Any]
    let iptc = tiffProperties[kCGImagePropertyIPTCDictionary as String] as? [String: Any]
    #expect(tiffProperties[kCGImagePropertyDepth as String] as? Int == 16)
    #expect(tiffTags?[kCGImagePropertyTIFFCompression as String] as? Int == 8)
    #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2025:04:03 12:00:00")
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
    let source = try await exportMovieWithSound(in: directory)
    let sourceTimes = try await exportFrameTimes(AVURLAsset(url: source))
    let h264 = directory.appending(path: "youtube.mp4")
    let hevc = directory.appending(path: "hevc.mov")
    let proRes = directory.appending(path: "master.mov")
    let cases: [(URL, String, [String: String], FourCharCode)] = [
        (h264, "youtube-1080p", ["codec": "h264"], kCMVideoCodecType_H264),
        (hevc, "high-def-video", ["codec": "hevc-10bit"], kCMVideoCodecType_HEVC),
        (proRes, "high-def-video", [:], kCMVideoCodecType_AppleProRes422),
    ]
    for (destination, preset, settings, codec) in cases {
        let plan = try await ProductionExport.plan(source: source, grade: Grade(), destination: destination,
                                                   preset: preset, aspect: "keep", settings: settings)
        let progress = ExportProgressRecorder()
        try await ProductionExport.run(source: source, grade: Grade(), destination: destination,
                                       preset: preset, aspect: "keep", includeLocation: destination == hevc,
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
        #expect(format.mediaSubType.rawValue == codec)
        let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries)
        #expect(primaries as? String == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(!plan.regridsFrameRate)
        let times = try await exportFrameTimes(asset)
        #expect(times.count == sourceTimes.count)
        #expect(zip(times, sourceTimes).allSatisfy { abs($0.seconds - $1.seconds) < 0.001 })
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        #expect(try await audio.load(.timeRange).duration.seconds > 0.9)
        let soundFormat = try #require(try await audio.load(.formatDescriptions).first)
        #expect(soundFormat.mediaSubType.rawValue == (destination == h264 ? kAudioFormatMPEG4AAC : kAudioFormatLinearPCM))
        let metadata = try await asset.load(.metadata)
        #expect(metadata.contains {
            $0.identifier == .quickTimeMetadataLocationISO6709 || $0.identifier == .identifier3GPUserDataLocation
        } == (destination == hevc))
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

@Test(.fastTest, .timeLimit(.minutes(1))) func productionPresetEstimatesAndRates() throws {
    let source = URL(fileURLWithPath: "/source.mov")
    let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let grade = Grade()
    let whatsapp = try ProductionExport.Configuration(source: source, preset: "whatsapp", settings: [:])
    let fitted = try whatsapp.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                      duration: 60, fps: 25, audioTrackCount: 1)
    #expect(fitted.width == 1280 && fitted.height == 720)
    #expect(fitted.videoBitrate == 1_200_000 && fitted.estimatedBytes == 9_720_000)
    #expect(fitted.warnings.count == 1)
    let over = try whatsapp.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                    duration: 120, fps: 25, audioTrackCount: 1)
    #expect(over.videoBitrate == 1_200_000 && over.estimatedBytes == 19_440_000)
    #expect(over.warnings.count == 2)

    let story = try ProductionExport.Configuration(source: source, preset: "instagram-story", settings: [:])
    let storyPlan = try story.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                      duration: 120, fps: 60)
    #expect(storyPlan.width == 1080 && storyPlan.height == 1920)
    #expect(storyPlan.framesPerSecond == 30 && storyPlan.duration == 120)
    #expect(storyPlan.warnings.count == 1)
    #expect(storyPlan.preflight.contains { $0.code == "story-duration" && $0.severity == .warning })

    let reel = try ProductionExport.Configuration(source: source, preset: "instagram-reel", settings: [:])
    let reelPlan = try reel.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                    duration: 120, fps: 60)
    #expect(reelPlan.width == 1080 && reelPlan.height == 1920)
    #expect(reelPlan.framesPerSecond == 60 && reelPlan.duration == 120)
    #expect(reelPlan.warnings.isEmpty)
    #expect(reelPlan.preflight.contains { $0.code == "reel-duration-recommended" && $0.severity == .info })
    let shortReel = try reel.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                     duration: 2, fps: 30)
    #expect(shortReel.warnings.count == 1)
    #expect(shortReel.preflight.contains { $0.code == "reel-duration-short" && $0.severity == .warning })
    let longReel = try reel.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                    duration: 901, fps: 30)
    #expect(longReel.warnings.count == 1)
    #expect(longReel.preflight.contains { $0.code == "reel-duration-long" && $0.severity == .warning })

    let uhd = try ProductionExport.Configuration(source: source, preset: "youtube-4k", settings: [:])
    let uhdPlan = try uhd.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4",
                                 duration: 10, fps: 60, audioTrackCount: 1)
    #expect(uhdPlan.width == 3840 && uhdPlan.height == 2160)
    // YouTube's 2160p48–60 SDR guidance is 53–68 Mbps; the preset encodes HEVC Main10.
    #expect(uhdPlan.framesPerSecond == 60 && uhdPlan.videoBitrate == 60_000_000 && uhdPlan.audioBitrate == 320_000)
    #expect(uhdPlan.codec == "hevc-10bit" && uhdPlan.dynamicRange == .sdr)
}

private func exportScratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyExport-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private func exportImageProperties(_ url: URL) throws -> [String: Any] {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
}

private func exportFrameTimes(_ asset: AVURLAsset) async throws -> [CMTime] {
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let frames = AVAssetReaderTrackOutput(track: track, outputSettings: GradeEngine.videoPixelSettings)
    reader.add(frames)
    try #require(reader.startReading())
    var times: [CMTime] = []
    while let sample = frames.copyNextSampleBuffer() {
        if sample.imageBuffer != nil { times.append(sample.presentationTimeStamp) }
    }
    if let error = reader.error { throw error }
    return times.sorted()
}

private func exportMovieWithSound(in directory: URL) async throws -> URL {
    let videoURL = directory.appending(path: "picture.mp4")
    try await writeTestVideo(to: videoURL, width: 96, height: 64) { _ in (128, 128, 128) }
    let wav = directory.appending(path: "sound.wav")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
    let channel = try #require(buffer.floatChannelData?[0])
    buffer.frameLength = buffer.frameCapacity
    for index in 0..<Int(buffer.frameLength) {
        channel[index] = 0.25 * sin(Float(index) * (2 * .pi * 440 / 48_000))
    }
    do {
        let file = try AVAudioFile(forWriting: wav, settings: format.settings)
        try file.write(from: buffer)
    }

    let composition = AVMutableComposition()
    for (url, mediaType): (URL, AVMediaType) in [(videoURL, .video), (wav, .audio)] {
        let asset = AVURLAsset(url: url)
        let input = try #require(try await asset.loadTracks(withMediaType: mediaType).first)
        let output = try #require(composition.addMutableTrack(withMediaType: mediaType,
                                                               preferredTrackID: kCMPersistentTrackID_Invalid))
        try output.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
                                   of: input, at: .zero)
    }
    let writer = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    let source = directory.appending(path: "clip.mov")
    writer.outputURL = source
    writer.outputFileType = .mov
    let location = AVMutableMetadataItem()
    location.identifier = .quickTimeMetadataLocationISO6709
    location.value = "+51.5000-000.1000/" as NSString
    location.dataType = kCMMetadataBaseDataType_UTF8 as String
    writer.metadata = [location]
    await writer.export()
    guard writer.status == .completed else { throw writer.error ?? LuttyError.message("Could not create movie fixture.") }
    return source
}
