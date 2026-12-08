@preconcurrency import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyUnify

// MARK: Fixtures

private func scratchDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyUnify-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private let chart = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Samples/Media/SLog3-Cine-MovingChart.mp4")

/// A PNG filled with horizontal colour bands (sRGB components, bottom to top).
private func still(_ url: URL, width: Int = 320, height: Int = 240, bands: [(Double, Double, Double)]) throws {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bandHeight = CGFloat(height) / CGFloat(bands.count)
    for (index, color) in bands.enumerated() {
        context.setFillColor(CGColor(colorSpace: GradeEngine.sRGB, components: [color.0, color.1, color.2, 1])!)
        context.fill(CGRect(x: 0, y: CGFloat(index) * bandHeight, width: CGFloat(width), height: bandHeight + 1))
    }
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
}

/// Stereo float PCM written as WAV. `sample` maps a time in seconds to one amplitude for both channels.
private func wave(_ url: URL, seconds: Double, sample: (Double) -> Float) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let frames = AVAudioFrameCount(seconds * 48_000)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let channels = try #require(buffer.floatChannelData)
    for index in 0..<Int(frames) {
        let value = sample(Double(index) / 48_000)
        channels[0][index] = value
        channels[1][index] = value
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
}

private func sine(_ frequency: Double, _ amplitude: Float) -> (Double) -> Float {
    { amplitude * Float(sin(2 * .pi * frequency * $0)) }
}

/// A kick-and-click track at a steady tempo.
private func clicks(bpm: Double, offset: Double = 0) -> (Double) -> Float {
    let period = 60 / bpm
    return { time in
        guard time >= offset else { return 0 }
        let phase = (time - offset).truncatingRemainder(dividingBy: period)
        guard phase < 0.08 else { return 0 }
        let decay = Float(exp(-phase * 60))
        return decay * Float(0.7 * sin(2 * .pi * 70 * phase) + 0.3 * sin(2 * .pi * 2_500 * phase))
    }
}

/// A short H.264 clip at 30 fps with a slowly changing solid colour, or a constant `color`, and optional AAC stereo audio.
private func clip(_ url: URL, seconds: Double, audio: ((Double) -> Float)? = nil, color: CIColor? = nil,
                  in directory: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 96,
    ])
    writer.add(input)
    var sound: AVAssetWriterInput?
    var description = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    if audio != nil {
        let soundInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ], sourceFormatHint: format)
        writer.add(soundInput)
        sound = soundInput
    }
    try #require(writer.startWriting())
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    let context = CIContext()
    let frames = Int(seconds * 30)
    let samples = Int(seconds * 48_000)
    var frame = 0
    var sample = 0
    var lastProgress = ContinuousClock.now
    while frame < frames || (sound != nil && sample < samples) {
        try #require(writer.status == .writing)
        var progressed = false
        if frame < frames, input.isReadyForMoreMediaData {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            let level = 0.3 + 0.4 * Double(frame) / Double(frames)
            context.render(CIImage(color: color ?? CIColor(red: level, green: 0.5, blue: 1 - level))
                .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 96)), to: pixels)
            try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
            frame += 1
            if frame == frames { input.markAsFinished() }
            progressed = true
        }
        if let sound, let audio, sample < samples, sound.isReadyForMoreMediaData {
            let count = min(4_096, samples - sample)
            var values = [Float](repeating: 0, count: count * 2)
            for index in 0..<count {
                let value = audio(Double(sample + index) / 48_000)
                values[index * 2] = value
                values[index * 2 + 1] = value
            }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 8, blockAllocator: nil,
                                               customBlockSource: nil, offsetToData: 0, dataLength: count * 8,
                                               flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            let data = try #require(block)
            values.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data,
                                                                       offsetIntoDestination: 0, dataLength: count * 8) }
            var buffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(sample), timescale: 48_000), packetDescriptions: nil,
                sampleBufferOut: &buffer)
            try #require(sound.append(try #require(buffer)))
            sample += count
            if sample == samples { sound.markAsFinished() }
            progressed = true
        }
        if progressed {
            lastProgress = ContinuousClock.now
        } else {
            guard ContinuousClock.now - lastProgress < .seconds(5) else {
                throw writer.error ?? LuttyError.message("Audio/video fixture writer stalled.")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

private func rgb(_ image: CIImage, x: Double, y: Double, engine: GradeEngine) -> [Float] {
    var pixel = [Float](repeating: 0, count: 4)
    let point = CGRect(x: (image.extent.width * x).rounded(), y: (image.extent.height * y).rounded(), width: 1, height: 1)
    pixel.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16, bounds: point, format: .RGBAf,
                              colorSpace: GradeEngine.rec709)
    }
    return Array(pixel.prefix(3))
}

private func chroma(_ pixel: [Float]) -> Float { (pixel.max() ?? 0) - (pixel.min() ?? 0) }

private struct OutputInfo {
    let width: Int
    let height: Int
    let fps: Float
    let duration: Double
    let videoDuration: Double
    let audioDuration: Double?
}

private func inspect(_ url: URL) async throws -> OutputInfo {
    let asset = AVURLAsset(url: url)
    let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let (size, fps, range) = try await video.load(.naturalSize, .nominalFrameRate, .timeRange)
    let audio = try await asset.loadTracks(withMediaType: .audio).first
    let audioRange = try await audio?.load(.timeRange)
    return OutputInfo(width: Int(size.width), height: Int(size.height), fps: fps, duration: try await asset.load(.duration).seconds,
                      videoDuration: range.duration.seconds, audioDuration: audioRange?.duration.seconds)
}

/// Amplitude of one frequency over a stretch of decoded stereo audio (Goertzel on the left channel).
private func level(of frequency: Double, in samples: [Float], from start: Double, to end: Double) -> Double {
    let first = Int(start * 48_000)
    let last = min(samples.count / 2, Int(end * 48_000))
    guard last > first else { return 0 }
    let coefficient = 2 * cos(2 * .pi * frequency / 48_000)
    var (previous, earlier) = (0.0, 0.0)
    for index in first..<last {
        let value = Double(samples[index * 2]) + coefficient * previous - earlier
        earlier = previous
        previous = value
    }
    let power = previous * previous + earlier * earlier - coefficient * previous * earlier
    return 2 * sqrt(max(0, power)) / Double(last - first)
}

private func decodedAudio(_ url: URL) async throws -> [Float] {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let reader = try UnifyPCMReader(asset: asset, tracks: tracks, rate: 48_000, channels: 2)
    var samples: [Float] = []
    while let chunk = try reader.next() { samples += chunk.samples }
    return samples
}

private func draftOptions(_ style: UnifyStyle) -> UnifyOptions {
    var options = UnifyOptions(style: style)
    options.draft = true
    options.canvas = .square1080
    options.framing = .fill
    return options
}

// MARK: Analysis

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyAnalysisClassifiesBrightnessAndDetectsEdits() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let dark = directory.appending(path: "dark.png")
    let bright = directory.appending(path: "bright.png")
    try still(dark, bands: [(0.08, 0.08, 0.1)])
    try still(bright, width: 200, height: 300, bands: [(0.9, 0.88, 0.85)])
    var edited = Grade()
    edited.look = Cube(stock: .warm)
    var cropped = Grade()
    cropped.crop = .square
    let items = try await Unify.analyze([UnifySource(url: dark), UnifySource(url: bright, grade: edited),
                                         UnifySource(url: dark, grade: cropped)])
    #expect(items.map(\.brightness) == [.dark, .bright, .dark])
    #expect(items[0].meanLuma < 0.15 && items[1].meanLuma > 0.75)
    #expect(items[0].kind == .photo && items[0].width == 320 && items[0].height == 240)
    #expect(items[2].width == 240 && items[2].height == 240)
    #expect(!items[0].hasEdits && items[1].hasEdits)
    #expect(items[0].captureDate != nil)

    await #expect(throws: LuttyError.self) {
        try await Unify.analyze([UnifySource(url: directory.appending(path: "notes.txt"))])
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyAnalysisMeasuresClipDurationAndAudio() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let talking = directory.appending(path: "talking.mov")
    try await clip(talking, seconds: 2, audio: { $0 < 0.5 ? 0 : sine(440, 0.3)($0) }, in: directory)
    let silent = directory.appending(path: "silent.mp4")
    try await clip(silent, seconds: 1, in: directory)
    let items = try await Unify.analyze([UnifySource(url: talking), UnifySource(url: silent)])
    #expect(items[0].kind == .clip && abs((items[0].duration ?? 0) - 2) < 0.05 && items[0].fps == 30)
    #expect(items[0].hasAudio && !items[1].hasAudio && items[1].activity == nil)
    #expect(items[0].width == 160 && items[0].height == 96)
    #expect(abs((items[0].soundStart ?? 0) - 0.5) < 0.06 && abs((items[0].soundEnd ?? 0) - 2) < 0.06)

    var muted = Grade()
    muted.audio.muted = true
    #expect(try await !Unify.analyze([UnifySource(url: talking, grade: muted)])[0].hasAudio)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPreparationReportsCompletionOnlyForAValidPlan() async throws {
    let progress = ProgressLog()
    await #expect(throws: LuttyError.self) {
        try await Unify.prepare([], options: UnifyOptions()) { await progress.add($0) }
    }
    #expect(await progress.values.isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyAnalysisHonorsCancellationFromItsLastProgressCallback() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try still(photo, bands: [(0.5, 0.4, 0.3)])
    let task = Task {
        try await Unify.analyze([UnifySource(url: photo)]) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyBeatTrackerFindsAKnownTempo() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let track = directory.appending(path: "clicks.wav")
    try wave(track, seconds: 10, sample: clicks(bpm: 120, offset: 0.1))
    let result = try await Unify.analyzeSoundtrack(track)
    let tempo = try #require(result.tempo)
    #expect(abs(tempo - 120) <= 2)
    #expect(abs(result.duration - 10) < 0.01)
    let later = result.beats.filter { $0 > 1 }
    #expect(later.count >= 16)
    for beat in later {
        let grid = 0.1 + ((beat - 0.1) / 0.5).rounded() * 0.5
        #expect(abs(beat - grid) <= 0.03, "beat \(beat) is off the grid at \(grid)")
    }

    let quiet = directory.appending(path: "silence.wav")
    try wave(quiet, seconds: 5) { _ in 0 }
    let silence = try await Unify.analyzeSoundtrack(quiet)
    #expect(silence.beats.isEmpty && silence.tempo == nil && abs(silence.duration - 5) < 0.01)
    let silentVideo = directory.appending(path: "silent.mp4")
    try await writeTestVideo(to: silentVideo)
    let picture = try await Unify.analyzeSoundtrack(silentVideo)
    #expect(picture.beats.isEmpty && abs(picture.duration - 1) < 0.05)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifySoundtrackAnalysisIsRepeatable() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // AVAssetReader's own conversion to the analysis rate moved with its run-dependent buffer boundaries; AAC at
    // 48 kHz gave a different envelope on most runs, so a handful of repeats exposes any return of that path.
    let movie = directory.appending(path: "clicks.mp4")
    try await clip(movie, seconds: 6, audio: clicks(bpm: 120, offset: 0.1), in: directory)
    let wav = directory.appending(path: "clicks.wav")
    try wave(wav, seconds: 6, sample: clicks(bpm: 120, offset: 0.1))
    for track in [movie, wav] {
        let first = try await Unify.analyzeSoundtrack(track)
        #expect(first.tempo != nil && !first.beats.isEmpty)
        for _ in 0..<5 {
            let again = try await Unify.analyzeSoundtrack(track)
            #expect(again == first, "\(track.lastPathComponent): \(String(describing: again.tempo)) vs \(String(describing: first.tempo))")
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyResamplerOutputIgnoresChunkBoundaries() throws {
    let source = 48_000.0
    let signal = (0..<Int(source)).map { clicks(bpm: 120, offset: 0.05)(Double($0) / source) }
    func resampled(chunk: Int) throws -> [Float] {
        let resampler = try UnifyResampler(from: source, to: UnifyBeatTracker.rate)
        var output: [Float] = []
        for start in stride(from: 0, to: signal.count, by: chunk) {
            output += try resampler.convert(Array(signal[start..<min(signal.count, start + chunk)]))
        }
        return output + (try resampler.finish())
    }
    let whole = try resampled(chunk: signal.count)
    #expect(abs(whole.count - Int(UnifyBeatTracker.rate)) <= 1)
    #expect((whole.map(abs).max() ?? 0) > 0.3)
    for chunk in [1, 333, 4_096, 5_662, 8_192] {
        #expect(try resampled(chunk: chunk) == whole, "chunks of \(chunk)")
    }
    let same = try UnifyResampler(from: UnifyBeatTracker.rate, to: UnifyBeatTracker.rate)
    #expect(try same.convert([0.25, -0.5]) == [0.25, -0.5] && (try same.finish()).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifySpectrumKeepsItsFFTBuffersAligned() throws {
    // vDSP_fft_zrip rounds differently for split buffers off 64-byte alignment, which made tempos heap-dependent.
    let size = UnifyBeatTracker.window
    let frame = (0..<size).map { Float(sin(Double($0) * 0.37) + 0.25 * cos(Double($0) * 2.9)) }
    var reference: [Float]?
    var ballast: [[Float]] = []
    for extra in 0..<8 {
        ballast.append([Float](repeating: 0, count: 200 + 4 * extra))
        let spectrum = try #require(UnifySpectrum(size: size))
        #expect(Int(bitPattern: spectrum.real) % UnifySpectrum.alignment == 0)
        #expect(Int(bitPattern: spectrum.imaginary) % UnifySpectrum.alignment == 0)
        var power = [Float](repeating: 0, count: size / 2)
        spectrum.power(of: frame, into: &power)
        if let reference { #expect(power == reference) } else { reference = power }
    }
    #expect(!ballast.isEmpty && UnifySpectrum(size: 500) == nil)
}

// MARK: Rendering

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyRendersPhotosToTheExpectedFile() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var sources: [UnifySource] = []
    for (index, color) in [(0.9, 0.2, 0.2), (0.2, 0.8, 0.3), (0.2, 0.3, 0.9)].enumerated() {
        let url = directory.appending(path: "photo\(index).png")
        try still(url, width: 480, height: 320, bands: [color, (0.9, 0.9, 0.8)])
        sources.append(UnifySource(url: url))
    }
    var options = UnifyOptions(style: .slideshow)
    options.draft = true
    options.photoSeconds = 1.2
    options.captions = .name
    options.endCard = UnifyCard(title: "Fin", seconds: 1, background: .picture)
    let project = try await Unify.prepare(sources, options: options)
    #expect(!project.plan.hasAudio && project.plan.width == 960 && project.plan.height == 540)
    let output = directory.appending(path: "slideshow.mp4")
    let progress = ProgressLog()
    let result = try await Unify.render(sources: sources, plan: project.plan, options: options, to: output) {
        await progress.add($0)
    }
    let info = try await inspect(output)
    #expect(info.width == 960 && info.height == 540 && abs(info.fps - 30) < 0.1)
    #expect(abs(info.duration - project.plan.duration) <= 1.0 / 30 + 1e-6)
    #expect(info.audioDuration == nil && !result.hasAudio)
    #expect(result.frameCount == project.plan.frameCount && result.fileSize > 0)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".") }.isEmpty)
    let reported = await progress.values
    #expect(reported.last == 1 && reported == reported.sorted())

    let originalIdentity = try #require(UnifyFileIdentity.regularFile(at: output))
    let originalBytes = try Data(contentsOf: output)
    let collision = try await #require(throws: UnifyPublicationFailure.self) {
        try await Unify.render(sources: sources, plan: project.plan, options: options, to: output)
    }
    #expect(collision.errnoCode == EEXIST)
    #expect(collision.url == output)
    #expect(UnifyFileIdentity.regularFile(at: output) == originalIdentity)
    #expect(try Data(contentsOf: output) == originalBytes)

    await #expect(throws: LuttyError.self) {
        try await Unify.render(sources: sources, plan: project.plan, options: options,
                               to: directory.appending(path: "movie.mov"))
    }
    await #expect(throws: LuttyError.self) {
        try await Unify.render(sources: Array(sources.prefix(1)), plan: project.plan, options: options,
                               to: directory.appending(path: "mismatch.mp4"))
    }
    var invalidPlan = project.plan
    invalidPlan.segments[0].index = Int.max
    await #expect(throws: LuttyError.self) {
        try await Unify.frame(sources: sources, plan: invalidPlan, options: options, at: 0)
    }
}

private actor ProgressLog {
    var values: [Double] = []
    func add(_ value: Double) { values.append(value) }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyCancellationLeavesNoFiles() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "photo.png")
    try still(url, bands: [(0.5, 0.4, 0.3)])
    var options = UnifyOptions(style: .screensaver)
    options.draft = true
    let sources = Array(repeating: UnifySource(url: url), count: 4)
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let output = directory.appending(path: "cancelled.mp4")
    let task = Task {
        try await Unify.render(sources: sources, plan: plan, options: options, to: output) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(left == ["photo.png"], "\(left)")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyPublicationPreservesADestinationClaimedDuringEncoding() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try still(photo, bands: [(0.5, 0.4, 0.3)])
    let sources = [UnifySource(url: photo)]
    var options = draftOptions(.slideshow)
    options.photoSeconds = 0.5
    let project = try await Unify.prepare(sources, options: options)
    let output = directory.appending(path: "occupied.mp4")
    let contents = Data("Competing export".utf8)

    let collision = try await #require(throws: UnifyPublicationFailure.self) {
        try await Unify.render(sources: sources, plan: project.plan, options: options, to: output) { _ in
            try? contents.write(to: output, options: .withoutOverwriting)
        }
    }
    #expect(collision.errnoCode == EEXIST && collision.url == output)
    #expect(UnifyInterruption.classify(collision, cancelRequested: true) == .failed(collision.localizedDescription))
    #expect(try Data(contentsOf: output) == contents)
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == ["photo.png", "occupied.mp4"])
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyRendersPhotosAndLogClipsTogether() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try still(photo, width: 300, height: 400, bands: [(0.7, 0.5, 0.3), (0.3, 0.5, 0.7)])
    var log = Grade()
    log.input = .slog3Cine
    let sources = [UnifySource(url: photo), UnifySource(url: chart, grade: log)]
    var options = UnifyOptions(style: .cinematic)
    options.draft = true
    options.photoSeconds = 1.5
    options.maxClipSeconds = 2
    let project = try await Unify.prepare(sources, options: options)
    #expect(project.plan.segments.map(\.kind) == [.photo, .clip])
    #expect(project.plan.segments[1].sourceStart == 1 && project.plan.letterbox)
    let output = directory.appending(path: "mixed.mp4")
    try await Unify.render(sources: sources, plan: project.plan, options: options, to: output)
    let info = try await inspect(output)
    #expect(info.width == 960 && info.height == 540)
    #expect(abs(info.duration - project.plan.duration) <= 1.0 / 30 + 1e-6)

    // Letterbox bars on a landscape canvas, picture inside.
    let engine = GradeEngine()
    let frame = try await Unify.frame(sources: sources, plan: project.plan, options: options, at: 2.5, engine: engine)
    #expect(frame.extent.size == CGSize(width: 960, height: 540))
    #expect((rgb(frame, x: 0.5, y: 0.03, engine: engine).max() ?? 1) < 0.01)
    #expect((rgb(frame, x: 0.5, y: 0.5, engine: engine).max() ?? 0) > 0.05)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyDissolveBlendsNeighbouringSegments() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let red = directory.appending(path: "red.png")
    let blue = directory.appending(path: "blue.png")
    try still(red, bands: [(1, 0, 0)])
    try still(blue, bands: [(0, 0, 1)])
    let sources = [UnifySource(url: red), UnifySource(url: blue)]
    var options = draftOptions(.slideshow)
    options.styling = .keepEdits
    options.motion = UnifyMotion.none
    options.photoSeconds = 2
    options.transitionSeconds = 0.8
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let engine = GradeEngine()
    let middle = plan.segments[1].start + 0.4
    let blend = rgb(try await Unify.frame(sources: sources, plan: plan, options: options, at: middle, engine: engine),
                    x: 0.5, y: 0.5, engine: engine)
    let before = rgb(try await Unify.frame(sources: sources, plan: plan, options: options, at: 1, engine: engine),
                     x: 0.5, y: 0.5, engine: engine)
    let after = rgb(try await Unify.frame(sources: sources, plan: plan, options: options, at: 2.5, engine: engine),
                    x: 0.5, y: 0.5, engine: engine)
    #expect(before[0] > 0.9 && before[2] < 0.1 && after[2] > 0.9 && after[0] < 0.1)
    #expect(abs(blend[0] - 0.5) < 0.12 && abs(blend[2] - 0.5) < 0.12, "\(blend) \(before) \(after)")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyNightVibeTurnsBrightColourfulStillsMonochrome() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "pastel.png")
    try still(url, bands: [(1, 0.75, 0.8), (0.75, 0.95, 1), (1, 0.95, 0.6)])
    let sources = [UnifySource(url: url)]
    let options = draftOptions(.nightVibe)
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments[0].brightness == .bright && plan.segments[0].look?.stockLook == .starkMono)
    let engine = GradeEngine()
    let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: plan.duration / 2, engine: engine)
    for y in [0.2, 0.5, 0.8] {
        #expect(chroma(rgb(frame, x: 0.5, y: y, engine: engine)) < 0.03)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterWipesFromOriginalToFinishedGrade() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "orange.png")
    try still(url, bands: [(0.95, 0.55, 0.1)])
    var mono = Grade()
    mono.look = Cube(stock: .starkMono)
    let sources = [UnifySource(url: url, grade: mono)]
    let options = draftOptions(.beforeAfter)
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let segment = plan.segments[0]
    let comparison = try #require(segment.comparison)
    #expect(segment.grading == .edits && plan.warnings.isEmpty)
    let engine = GradeEngine()
    func frame(_ time: Double) async throws -> CIImage {
        try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
    }
    let early = try await frame(comparison.beforeEnd * 0.8)
    let late = try await frame(comparison.wipeEnd + 0.5)
    #expect(chroma(rgb(early, x: 0.5, y: 0.5, engine: engine)) > 0.5)
    #expect(chroma(rgb(late, x: 0.5, y: 0.5, engine: engine)) < 0.03)
    let wiping = try await frame((comparison.beforeEnd + comparison.wipeEnd) / 2)
    #expect(chroma(rgb(wiping, x: 0.2, y: 0.5, engine: engine)) < 0.03)
    #expect(chroma(rgb(wiping, x: 0.8, y: 0.5, engine: engine)) > 0.5)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyMixesClipAudioUnderADuckedSoundtrack() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try still(photo, bands: [(0.4, 0.5, 0.6)])
    let talking = directory.appending(path: "talking.mov")
    try await clip(talking, seconds: 2.5, audio: sine(1_000, 0.25), in: directory)
    let music = directory.appending(path: "music.wav")
    try wave(music, seconds: 1.5, sample: sine(220, 0.3))
    let sources = [UnifySource(url: photo), UnifySource(url: talking)]
    var options = draftOptions(.slideshow)
    options.photoSeconds = 2
    options.transition = .cut
    options.audio.soundtrack = music
    options.audio.fadeOutSeconds = 0.3
    let project = try await Unify.prepare(sources, options: options)
    #expect(project.plan.hasAudio && project.plan.segments[1].playsAudio)
    let output = directory.appending(path: "mix.mp4")
    let result = try await Unify.render(sources: sources, plan: project.plan, options: options, to: output)
    #expect(result.hasAudio)
    let info = try await inspect(output)
    let audioDuration = try #require(info.audioDuration)
    #expect(abs(audioDuration - project.plan.duration) < 0.05)
    #expect(abs(info.videoDuration - project.plan.duration) <= 1.0 / 30 + 1e-6)

    let samples = try await decodedAudio(output)
    #expect(samples.allSatisfy { abs($0) <= 1 })
    let musicAlone = level(of: 220, in: samples, from: 0.6, to: 1.6)
    let musicUnderClip = level(of: 220, in: samples, from: 2.6, to: 3.6)
    let speech = level(of: 1_000, in: samples, from: 2.6, to: 3.6)
    // The soundtrack loops past its 1.5 s length and drops by about 9.5 dB while the clip plays.
    #expect(musicAlone > 0.1)
    #expect(speech > 0.05)
    #expect(musicUnderClip < musicAlone * 0.5 && musicUnderClip > musicAlone * 0.15)
    #expect(level(of: 1_000, in: samples, from: 0.6, to: 1.6) < 0.01)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyBeatSyncRenderFollowsTheClickTrack() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var sources: [UnifySource] = []
    for index in 0..<3 {
        let url = directory.appending(path: "photo\(index).png")
        try still(url, bands: [(0.2 + 0.3 * Double(index), 0.5, 0.4)])
        sources.append(UnifySource(url: url))
    }
    let track = directory.appending(path: "clicks.wav")
    try wave(track, seconds: 8, sample: clicks(bpm: 120, offset: 0.25))
    var options = draftOptions(.beatSync)
    options.photoSeconds = 1
    options.audio.soundtrack = track
    let project = try await Unify.prepare(sources, options: options)
    #expect(project.plan.beatSynced && project.soundtrack?.beats.isEmpty == false)
    #expect(project.plan.segments.dropFirst().allSatisfy { segment in
        project.soundtrack?.beats.contains { abs($0 - segment.start) < 0.5 / 30 } == true
    })
    let output = directory.appending(path: "beats.mp4")
    try await Unify.render(sources: sources, plan: project.plan, options: options, to: output)
    let info = try await inspect(output)
    #expect(info.audioDuration != nil)
    #expect(abs(info.duration - project.plan.duration) <= 1.0 / 30 + 0.03)
    let samples = try await decodedAudio(output)
    #expect((samples.map(abs).max() ?? 0) > 0.1)
}

// MARK: Before / After labels and short shots

/// Rec.709 luma of every pixel in `rect` of `image`.
private func lumas(_ image: CIImage, in rect: CGRect, engine: GradeEngine) -> [Float] {
    let bounds = rect.integral
    let width = Int(bounds.width)
    let height = Int(bounds.height)
    guard width > 0, height > 0 else { return [] }
    var pixels = [Float](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 16, bounds: bounds, format: .RGBAf,
                              colorSpace: GradeEngine.rec709)
    }
    return stride(from: 0, to: pixels.count, by: 4).map { 0.2126 * pixels[$0] + 0.7152 * pixels[$0 + 1] + 0.0722 * pixels[$0 + 2] }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterLabelsStayLegibleOnWhite() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "white.png")
    try still(url, width: 64, height: 36, bands: [(1, 1, 1)])
    var options = draftOptions(.beforeAfter)
    options.styling = .keepEdits
    options.photoSeconds = 3
    let sources = [UnifySource(url: url)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let segment = plan.segments[0]
    let comparison = try #require(segment.comparison)
    let engine = GradeEngine()
    let compositor = try UnifyCompositor(sources: sources, plan: plan, options: options, engine: engine)
    for (text, left, time) in [("BEFORE", false, (plan.clearSpan(of: 0).lowerBound + comparison.beforeEnd) / 2),
                               ("AFTER", true, (comparison.wipeEnd + plan.clearSpan(of: 0).upperBound) / 2)] {
        let rect = try #require(compositor.labelRect(for: compositor.comparisonLabel(text, left: left)))
        // Large enough to read on a phone: at least 3% of the 540 px draft canvas tall, inside the canvas.
        #expect(rect.height >= 0.03 * Double(plan.height) && CGRect(x: 0, y: 0, width: plan.width, height: plan.height).contains(rect))
        #expect(left ? rect.midX < Double(plan.width) / 2 : rect.midX > Double(plan.width) / 2)
        let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: segment.start + time, engine: engine)
        let inside = lumas(frame, in: rect, engine: engine)
        let dark = inside.filter { $0 < 0.6 }.count
        // The plate darkens most of the label box on a white picture, and the white text still reads on top of it.
        #expect(Double(dark) > 0.4 * Double(inside.count), "\(text): \(dark) of \(inside.count) pixels dark")
        #expect((inside.max() ?? 0) > 0.85, "\(text) text is missing")
        // Beside the text, inside the plate's padding, the picture shows through: translucent, not opaque black.
        let plate = lumas(frame, in: CGRect(x: rect.minX + rect.height * 0.2, y: rect.midY, width: 1, height: 1), engine: engine)
        #expect((0.3...0.6).contains(plate.first ?? 0), "\(text) plate \(plate)")
        // Outside the plate the picture is untouched.
        let beside = lumas(frame, in: CGRect(x: rect.midX - 4, y: rect.minY - 24, width: 8, height: 8), engine: engine)
        #expect((beside.min() ?? 0) > 0.9, "\(text) plate leaked")
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyBeforeAfterShowsTheOriginalOfAShortClip() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photoURL = directory.appending(path: "orange.png")
    try still(photoURL, width: 64, height: 36, bands: [(0.95, 0.55, 0.1)])
    let clipURL = directory.appending(path: "short.mp4")
    try await clip(clipURL, seconds: 1, color: CIColor(red: 0.95, green: 0.55, blue: 0.1), in: directory)
    var mono = Grade()
    mono.look = Cube(stock: .starkMono)
    let sources = [UnifySource(url: photoURL, grade: mono), UnifySource(url: clipURL, grade: mono),
                   UnifySource(url: photoURL, grade: mono)]
    var options = draftOptions(.beforeAfter)
    options.photoSeconds = 1.5
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let segment = try #require(plan.segments.first { $0.kind == .clip })
    let comparison = try #require(segment.comparison)
    let span = plan.clearSpan(of: segment.index)
    #expect(comparison.beforeEnd > span.lowerBound && comparison.wipeEnd < span.upperBound)
    let engine = GradeEngine()
    func centre(_ local: Double) async throws -> [Float] {
        rgb(try await Unify.frame(sources: sources, plan: plan, options: options, at: segment.start + local, engine: engine),
            x: 0.5, y: 0.5, engine: engine)
    }
    // Clear of the incoming dissolve, the clip shows its original colour; after the wipe, its monochrome grade.
    let original = try await centre((span.lowerBound + comparison.beforeEnd) / 2)
    let finished = try await centre((comparison.wipeEnd + span.upperBound) / 2)
    #expect(chroma(original) > 0.2, "\(original)")
    #expect(chroma(finished) < 0.03, "\(finished)")
    let poster = plan.posterTime(for: segment.index)
    #expect(plan.activeSegments(at: poster).map(\.index) == [segment.index])
    let posterPixel = rgb(try await Unify.frame(sources: sources, plan: plan, options: options, at: poster, engine: engine),
                          x: 0.5, y: 0.5, engine: engine)
    #expect(chroma(posterPixel) < 0.03, "The poster shows the clip's own finished grade: \(posterPixel)")
}
