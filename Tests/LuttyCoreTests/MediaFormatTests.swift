import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func toolAvailabilityMatchesFullCapabilities() {
    #expect(MediaFormats.ffmpegAvailable == MediaFormats.capabilities.ffmpegAvailable)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func customPNGPreservesAlphaThroughPaddingAndGrading() async throws {
    let directory = try makeMediaFormatScratch()
    defer { try? FileManager.default.removeItem(at: directory) }

    let engine = GradeEngine()
    let source = directory.appending(path: "transparent.png")
    let destination = directory.appending(path: "graded.png")
    let pixels = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 0.5))
        .cropped(to: CGRect(x: 0, y: 0, width: 80, height: 40))
    try engine.context.writePNGRepresentation(of: pixels, to: source, format: .RGBA8, colorSpace: GradeEngine.sRGB)

    var grade = Grade()
    grade.autoMode = .off
    grade.look = Cube(stock: .warm)
    grade.strength = 0.75
    let settings = ["format": "png", "aspect": "1:1", "longEdge": "40"]
    let plan = try await ProductionExport.plan(source: source, grade: grade, destination: destination,
                                               preset: "custom", aspect: "keep", settings: settings)
    #expect(plan.container == "png" && plan.preservesAlpha && plan.jpegQuality == nil)
    #expect(plan.width == 40 && plan.height == 40)
    try await ProductionExport.run(source: source, grade: grade, destination: destination,
                                   preset: "custom", aspect: "keep", includeLocation: false, settings: settings)
    let result = try engine.openStill(destination)
    #expect(sample(result, at: CGPoint(x: 20, y: 3), engine: engine)[3] == 0)
    let transparentPixels = sample(result, at: CGPoint(x: 20, y: 16), engine: engine)
    #expect(abs(Int(transparentPixels[3]) - 128) <= 1)
    let details = try await MediaFormats.probe(destination)
    #expect(details.container == "png" && details.decoderAvailable && details.hasAlpha == true)
    let preview = ProductionExport.renderPreview(pixels, plan: plan, grade: grade, engine: engine,
                                                 size: CGSize(width: 20, height: 20))
    #expect(preview.extent.size == CGSize(width: 20, height: 20))
    #expect(sample(preview, at: CGPoint(x: 10, y: 3), engine: engine)[3] == 0)

    #expect(throws: LuttyError.self) {
        try ProductionExport.outputExtensions(source: source, preset: "custom",
                                              settings: ["format": "png", "targetBytes": "100000"])
    }

    let jpeg = directory.appending(path: "flattened.jpeg")
    let jpegSettings = ["format": "jpeg", "aspect": "1:1", "longEdge": "40", "jpegBackground": "#1738cf"]
    try await ProductionExport.run(source: source, grade: grade, destination: jpeg,
                                   preset: "custom", aspect: "keep", includeLocation: false, settings: jpegSettings)
    let jpegDetails = try await MediaFormats.probe(jpeg)
    #expect(jpegDetails.container == "jpeg" && jpegDetails.decoderAvailable)
    let flattened = try engine.openStill(jpeg)
    let rgb = sample(flattened, at: CGPoint(x: 20, y: 3), engine: engine)
    #expect(zip(rgb.prefix(3), [23, 56, 207]).allSatisfy { abs(Int($0) - $1) <= 7 })
}

/// Sony's name for HEIF. The A7C II writes it in place of JPEG.
@Test(.fastTest, .timeLimit(.minutes(1))) func sonyHIFPhotosOpenAsStills() async throws {
    let directory = try makeMediaFormatScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "DSC00001.HIF")
    let engine = GradeEngine()
    let picture = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
    try engine.context.writeHEIFRepresentation(of: picture, to: photo, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    #expect(MediaFormats.isStill(photo) && MediaFiles.isMedia(photo))
    #expect(PreviewMedia.defaultInput(for: photo, inherited: nil) == .display)
    #expect(try engine.openStill(photo).extent.size == CGSize(width: 64, height: 36))
    let copy = try await QuickDelivery.write(photo, grade: Grade(), target: .whatsApp, into: directory, engine: engine)
    #expect(copy.pathExtension == "jpg")
    // An export gets a name its own format goes by.
    #expect(try !ProductionExport.outputExtensions(source: photo, preset: "custom", settings: ["format": "heif"]).contains("hif"))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func customVideoContainersRetainCodecSelectionAndValidateFormat() throws {
    let source = URL(fileURLWithPath: "/source.mkv")
    #expect(MediaFiles.isMedia(source))
    #expect(try ProductionExport.outputExtensions(source: source, preset: "custom",
                                                  settings: ["container": "mov", "codec": "h265"]) == ["mov"])
    #expect(try ProductionExport.outputExtensions(source: source, preset: "custom",
                                                  settings: ["container": "mkv", "codec": "h264", "targetBytes": "150000"]) == ["mkv"])
    #expect(try ProductionExport.outputExtensions(source: source, preset: "custom",
                                                  settings: ["codec": "prores-422-hq"]) == ["mov"])
    #expect(throws: LuttyError.self) {
        try ProductionExport.outputExtensions(source: source, preset: "custom",
                                              settings: ["container": "mkv", "codec": "prores-422"])
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
func matroskaPreparationKeepsPictureAndAudioAndExportsSelectedContainer() async throws {
    let tools = try FFmpegTools()
    let directory = try makeMediaFormatScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let captions = directory.appending(path: "fixture.srt")
    try "1\n00:00:00,000 --> 00:00:00,800\nFixture text\n".write(to: captions, atomically: true, encoding: .utf8)
    let source = directory.appending(path: "source.mkv")
    _ = try await FFmpegCall.run(tools.ffmpeg, arguments: [
        "-v", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24:duration=1",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
        "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=1",
        "-i", captions.path, "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s",
        "-c:v", "libx264", "-threads:v", "1", "-c:a:0", "aac", "-c:a:1", "flac", "-c:s", "srt",
        "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fra",
        "-metadata", "creation_time=2025-04-03T12:00:00Z", "-metadata", "location=+51.5000-000.1000/",
        "-f", "matroska", source.path,
    ], title: "make the test clip")

    let modified = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)
    let probe = try await MediaFormats.probe(source)
    #expect(probe.container == "mkv" && probe.fps == 24 && probe.decoderAvailable)
    #expect(probe.width == 160 && probe.height == 90)
    #expect(probe.audioTracks.map(\.codec) == ["aac", "flac"])
    #expect(probe.warnings.contains("MKV subtitle tracks are omitted."))
    async let requestA = MediaFormats.prepareVideoWithWarnings(source)
    async let requestB = MediaFormats.prepareVideoWithWarnings(source)
    let (prepared, repeated) = try await (requestA, requestB)
    defer { try? FileManager.default.removeItem(at: prepared.url) }
    #expect(prepared.url == repeated.url && prepared.url != source)
    #expect(prepared.warnings == probe.warnings)
    let native = try await MediaFormats.probe(prepared.url)
    #expect(native.container == "mov" && native.audioTracks.map(\.codec) == ["aac", "aac"])
    #expect(try await frameHashes(source, tools: tools) == frameHashes(prepared.url, tools: tools))
    let poster = try await PreviewMedia.poster(from: source, longEdge: 80)
    #expect(poster.image.extent.width == 80)
    let frame = try await GradeEngine().captureVideoFrame(from: source, at: 0.6, with: Grade())
    #expect(frame.image.extent.width == 160)

    let encoded = directory.appending(path: "output.mkv")
    let settings = ["container": "mkv", "codec": "h265"]
    let plan = try await ProductionExport.plan(source: source, grade: Grade(), destination: encoded,
                                               preset: "custom", aspect: "keep", settings: settings)
    #expect(plan.codec == "hevc" && plan.container == "mkv" && plan.backend == "ffmpeg")
    #expect(plan.warnings.count > probe.warnings.count)
    try await ProductionExport.run(source: source, grade: Grade(), destination: encoded, preset: "custom",
                                   aspect: "keep", includeLocation: false, settings: settings)
    let output = try await MediaFormats.probe(encoded)
    #expect(output.container == "mkv" && output.videoTracks.first?.codec == "hevc")
    #expect(output.audioTracks.map(\.codec) == ["aac", "aac"])
    #expect(abs((output.duration ?? 0) - (plan.duration ?? 0)) < 0.1)
    let stripped = try await MatroskaMedia.inspect(encoded, ffprobe: tools.ffprobe)
    #expect(stripped.format.tags?.keys.contains(where: { $0.localizedCaseInsensitiveContains("location") }) != true)

    let target = directory.appending(path: "budget.mkv")
    let budgetSettings = ["container": "mkv", "codec": "h264", "targetBytes": "100000"]
    let budgetPlan = try await ProductionExport.plan(source: source, grade: Grade(), destination: target,
                                                     preset: "custom", aspect: "keep", settings: budgetSettings)
    #expect(budgetPlan.container == "mkv" && budgetPlan.codec == "h264" && budgetPlan.targetBytes == 100_000)
    try await ProductionExport.run(source: source, grade: Grade(), destination: target, preset: "custom",
                                   aspect: "keep", includeLocation: true, settings: budgetSettings)
    let budgetOutput = try await MatroskaMedia.inspect(target, ffprobe: tools.ffprobe)
    #expect(budgetOutput.primary?.name == "h264")
    #expect(budgetOutput.format.tags?.keys.contains(where: { $0.localizedCaseInsensitiveContains("location") }) == true)
    #expect(try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= 100_000)

    let outputMOV = directory.appending(path: "output.mov")
    try await ProductionExport.run(source: source, grade: Grade(), destination: outputMOV, preset: "custom",
                                   aspect: "keep", includeLocation: false,
                                   settings: ["container": "mov", "codec": "h264"])
    let outputMP4Suffix = directory.appending(path: "output.mp4")
    try FileManager.default.copyItem(at: outputMOV, to: outputMP4Suffix)
    let actualContainer = try await MediaFormats.probe(outputMP4Suffix)
    #expect(actualContainer.container == "mov" && actualContainer.videoTracks.first?.codec == "h264")
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(!leftovers.contains(where: { $0.hasPrefix(".lutty-") }))

    let byteCount = try #require(source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    let file = try FileHandle(forWritingTo: source)
    try file.write(contentsOf: Data(repeating: 0, count: byteCount))
    try file.close()
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)
    await #expect(throws: LuttyError.self) { try await MediaFormats.prepareVideo(source) }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)),
      .enabled(if: MediaFormats.capabilities.ffmpegAvailable), arguments: [false, true])
func matroskaReadersHoldRemuxThroughDelayedSeeksAndReleaseIt(edited: Bool) async throws {
    let tools = try FFmpegTools()
    let directory = try makeMediaFormatScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = MatroskaDiskCache(directory: directory.appending(path: "cache"), byteLimit: 1)
    let a = directory.appending(path: "a.mkv")
    let b = directory.appending(path: "b.mkv")
    let c = directory.appending(path: "c.mkv")
    _ = try await FFmpegCall.run(tools.ffmpeg, arguments: [
        "-v", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=24:duration=1",
        "-c:v", "libx264", "-threads:v", "1", "-f", "matroska", a.path,
    ], title: "make tiny lease fixture")
    try FileManager.default.copyItem(at: a, to: b)
    try FileManager.default.copyItem(at: a, to: c)

    func openReader() async throws -> (URL, () async throws -> Void) {
        let prepared = try await MatroskaMedia.prepare(a, tools: tools, diskCache: cache)
        let original = prepared.makeAsset(preciseTiming: true)
        if edited {
            var edits = TimelineEdits()
            let split = edits.split(at: 0.75, sourceDuration: 1)
            let tail = try #require(split)
            let deleted = edits.delete(segmentID: tail, sourceDuration: 1)
            try #require(deleted)
            let pixelSettings = try await GradeEngine.videoPixelSettings(for: original)
            let composition = try await edits.asset(from: original)
            try #require(composition is AVComposition)
            let reverse = try await ReverseFrameBuffer(asset: composition, pixelSettings: pixelSettings)
            return (prepared.url, {
                let window = try await reverse.window(endingAt: CMTime(value: 1, timescale: 2))
                #expect(!window.frames.isEmpty)
            })
        }
        let frames = try await VideoFrameTimeline(asset: original)
        return (prepared.url, {
            let frame = try await frames.frame(at: 0.5, input: .display)
            #expect(frame.image.extent.size == CGSize(width: 64, height: 36))
        })
    }

    func delayedRead() async throws -> URL {
        let (url, read) = try await openReader()
        let second = try await MatroskaMedia.prepare(b, tools: tools, diskCache: cache).url
        _ = try await MatroskaMedia.prepare(c, tools: tools, diskCache: cache)
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(FileManager.default.fileExists(atPath: url.path))
        try await read()
        return url
    }

    let url = try await delayedRead()
    _ = try await MatroskaMedia.prepare(c, tools: tools, diskCache: cache)
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cancellingFFmpegStopsWaitingForProcess() async throws {
    let child = Task {
        try await FFmpegCall.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], title: "test cancellation")
    }
    try await Task.sleep(for: .milliseconds(80))
    let start = ContinuousClock.now
    child.cancel()
    await #expect(throws: CancellationError.self) { try await child.value }
    #expect(ContinuousClock.now - start < .seconds(3))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func matroskaLanguageTagSanitizesAndRejectsUnsafeValues() {
    #expect(MatroskaMedia.languageTag(from: ["language": "eng"]) == "eng")
    #expect(MatroskaMedia.languageTag(from: ["language": "jpn"]) == "jpn")
    #expect(MatroskaMedia.languageTag(from: ["language": "und"]) == "und")
    #expect(MatroskaMedia.languageTag(from: ["language": "zh-Hant"]) == "zh-Hant")
    #expect(MatroskaMedia.languageTag(from: ["LANGUAGE": " fra "]) == "fra")
    #expect(MatroskaMedia.languageTag(from: ["language": String(repeating: "a", count: 16)]) == String(repeating: "a", count: 16))

    #expect(MatroskaMedia.languageTag(from: nil) == nil)
    #expect(MatroskaMedia.languageTag(from: [:]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": ""]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "   \t\n "]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "\0"]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "eng\0bad"]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "en\0"]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": String(repeating: "a", count: 17)]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "en g"]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "eng\nfoo"]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "en\u{7f}g"]) == nil)
    #expect(MatroskaMedia.languageTag(from: ["language": "français"]) == nil)

    #expect(MatroskaMedia.metadataValue(["location": "+51.5-000.1/"], keys: ["location"]) == "+51.5-000.1/")
    #expect(MatroskaMedia.metadataValue(["location": "   "], keys: ["location"]) == nil)
    #expect(MatroskaMedia.metadataValue(["location": "+51.5\0bad"], keys: ["location"]) == nil)
}

private func makeMediaFormatScratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyFormats-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private func sample(_ image: CIImage, at location: CGPoint, engine: GradeEngine) -> [UInt8] {
    var values = [UInt8](repeating: 0, count: 4)
    values.withUnsafeMutableBytes { bytes in
        engine.context.render(image, toBitmap: bytes.baseAddress!, rowBytes: 4,
                              bounds: CGRect(origin: location, size: CGSize(width: 1, height: 1)),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    return values
}

private func frameHashes(_ source: URL, tools: FFmpegTools) async throws -> [Substring] {
    let result = try await FFmpegCall.run(tools.ffmpeg, arguments: [
        "-v", "error", "-nostdin", "-protocol_whitelist", "file", "-i", source.path, "-map", "0:v:0",
        "-threads:v", "1", "-pix_fmt", "yuv420p", "-f", "framemd5", "-",
    ], title: "hash the test clip's decoded frames")
    return String(decoding: result, as: UTF8.self).split(whereSeparator: \.isNewline)
        .filter { !$0.hasPrefix("#") }.compactMap { $0.split(separator: ",").last }
}
