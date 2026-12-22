@preconcurrency import AVFoundation
import CoreImage
import Darwin
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
import LuttyTestSupport
@testable import LuttyCore
@testable import LuttyUnify

// Unify must look and sound like the rest of Lutty: the same geometry, log decoding, loudness and limiting
// as the editor and production export, plus the acceptance behaviour of each style.

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyUnifyParity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

/// A PNG of horizontal bands (sRGB, bottom to top).
private func bandedStill(_ url: URL, width: Int = 320, height: Int = 240, bands: [(Double, Double, Double)]) throws {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bandHeight = CGFloat(height) / CGFloat(bands.count)
    for (index, color) in bands.enumerated() {
        context.setFillColor(CGColor(colorSpace: GradeEngine.sRGB, components: [color.0, color.1, color.2, 1])!)
        context.fill(CGRect(x: 0, y: CGFloat(index) * bandHeight, width: CGFloat(width), height: bandHeight + 1))
    }
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
}

/// Stereo float WAV at 48 kHz.
private func wav(_ url: URL, seconds: Double, sample: (Double) -> Float) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let frames = AVAudioFrameCount((seconds * 48_000).rounded())
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let channels = try #require(buffer.floatChannelData)
    for index in 0..<Int(frames) {
        let value = sample(Double(index) / 48_000)
        channels[0][index] = value
        channels[1][index] = value
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

/// A small H.264 clip with a solid picture and an AAC (or uncompressed float) stereo track.
private func toneClip(_ url: URL, seconds: Double, pcm: Bool = false, picture: ((Int) -> CIColor)? = nil,
                      audio: @escaping (Double) -> Float) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 96,
    ])
    writer.add(input)
    var description = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm ? nil : [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
    ], sourceFormatHint: format)
    writer.add(sound)
    try #require(writer.startWriting())
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    let context = CIContext()
    let frames = Int(seconds * 30)
    let samples = Int(seconds * 48_000)
    var (frame, sample) = (0, 0)
    var lastProgress = ContinuousClock.now
    while frame < frames || sample < samples {
        var progressed = false
        if frame < frames, input.isReadyForMoreMediaData {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            context.render(CIImage(color: picture?(frame) ?? CIColor(red: 0.4, green: 0.5, blue: 0.6))
                .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 96)), to: pixels)
            #expect(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
            frame += 1
            if frame == frames { input.markAsFinished() }
            progressed = true
        }
        if sample < samples, sound.isReadyForMoreMediaData {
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
            #expect(sound.append(try #require(buffer)))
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

private func pixel(_ image: CIImage, x: Double, y: Double, engine: GradeEngine) -> [Float] {
    var value = [Float](repeating: 0, count: 4)
    let point = CGRect(x: (image.extent.width * x).rounded(.down), y: (image.extent.height * y).rounded(.down),
                       width: 1, height: 1)
    value.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16, bounds: point, format: .RGBAf,
                              colorSpace: GradeEngine.rec709)
    }
    return Array(value.prefix(3))
}

/// The brightest pixel along a horizontal line through the frame.
private func rowMaximum(_ image: CIImage, y: Double, engine: GradeEngine) -> Float {
    let width = Int(image.extent.width)
    var row = [Float](repeating: 0, count: width * 4)
    row.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 16,
                              bounds: CGRect(x: 0, y: (image.extent.height * y).rounded(.down), width: CGFloat(width), height: 1),
                              format: .RGBAf, colorSpace: GradeEngine.rec709)
    }
    return stride(from: 0, to: row.count, by: 4).map { min(row[$0], row[$0 + 1], row[$0 + 2]) }.max() ?? 0
}

private func luma(_ rgb: [Float]) -> Float { 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2] }

/// Amplitude of a sine at `frequency` in the left channel of interleaved stereo (Goertzel).
private func tone(_ frequency: Double, in samples: [Float], from start: Double, to end: Double) -> Double {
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
    return 2 * sqrt(max(0, previous * previous + earlier * earlier - coefficient * previous * earlier)) / Double(last - first)
}

private func decoded(_ url: URL) async throws -> [Float] {
    let asset = AVURLAsset(url: url)
    let reader = try UnifyPCMReader(asset: asset, tracks: try await asset.loadTracks(withMediaType: .audio),
                                    rate: 48_000, channels: 2)
    var samples: [Float] = []
    while let chunk = try reader.next() { samples += chunk.samples }
    return samples
}

/// Every chunk the mixer produces for a plan, as raw float stereo (before AAC).
private func mixed(_ sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions) async throws -> [Float] {
    let mixer = try await UnifyAudioMixer(sources: sources, plan: plan, options: options, progress: nil)
    var samples: [Float] = []
    while let chunk = try mixer.next() { samples += chunk }
    #expect(samples.count == mixer.totalFrames * 2)
    return samples
}

private func draft(_ style: UnifyStyle) -> UnifyOptions {
    var options = UnifyOptions(style: style)
    options.draft = true
    options.canvas = .square1080
    options.framing = .fill
    return options
}

// MARK: Picture parity

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeKeepsEveryAlignmentEditOfTheFinishedGrade() throws {
    var grade = Grade()
    grade.input = .slog3Cine
    grade.rendering = .punchy
    grade.crop = .custom
    grade.customCropRatio = 1.25
    grade.geometry.quarterTurns = 1
    grade.geometry.straighten = 4
    grade.geometry.rawLensCorrection = true
    grade.look = Cube(stock: .warm)
    grade.strength = 0.6
    grade.picture.contrast = 0.4
    grade.picture.vignette = 0.3
    grade.autoMode = .auto
    var text = TextOverlay(kind: .text)
    text.content = "Hello"
    grade.textOverlays = [text]

    let before = grade.unifyBefore
    #expect(before.look == nil && before.picture == PictureAdjustments() && before.textOverlays.isEmpty)
    #expect(before.styleLayers.isEmpty && before.autoMode == .off && before.autoAdjustment == nil)
    #expect(before.input == .slog3Cine && before.rendering == .punchy && before.geometry == grade.geometry)
    #expect(before.customCropRatio == 1.25 && before.timeline == grade.timeline)
    let source = CGRect(x: 0, y: 0, width: 6_000, height: 4_000)
    #expect(before.cropBounds(in: source) == grade.cropBounds(in: source))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterStaysAlignedThroughTheWipeOnARotatedPicture() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "bands.png")
    // Dark at the bottom, light at the top; a quarter turn makes the bands vertical.
    try bandedStill(url, bands: [(0.12, 0.12, 0.12), (0.88, 0.88, 0.88)])
    var grade = Grade()
    grade.geometry.quarterTurns = 1
    grade.look = Cube(stock: .starkMono)
    let sources = [UnifySource(url: url, grade: grade)]
    let options = draft(.beforeAfter)
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let comparison = try #require(plan.segments[0].comparison)
    let engine = GradeEngine()
    for time in [comparison.beforeEnd * 0.8, (comparison.beforeEnd + comparison.wipeEnd) / 2, comparison.wipeEnd + 0.4] {
        let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
        let left = luma(pixel(frame, x: 0.2, y: 0.5, engine: engine))
        let right = luma(pixel(frame, x: 0.8, y: 0.5, engine: engine))
        let top = luma(pixel(frame, x: 0.2, y: 0.7, engine: engine))
        let bottom = luma(pixel(frame, x: 0.2, y: 0.3, engine: engine))
        // Both sides show the turned picture: the bands run left to right, never top to bottom.
        #expect(abs(left - right) > 0.3, "at \(time): left \(left) right \(right)")
        #expect(abs(top - bottom) < 0.05, "at \(time): top \(top) bottom \(bottom)")
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyShowsQuarterTurnedClipsUpright() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The encoded picture is red, green over blue, yellow. `corners` is what a viewer should see, top row first.
    let turns: [(label: String, transform: CGAffineTransform, corners: [[Bool]])] = [
        ("90", CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0),
         [[false, false, true], [true, false, false], [true, true, false], [false, true, false]]),
        ("270", CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 64),
         [[false, true, false], [true, true, false], [true, false, false], [false, false, true]]),
    ]
    let engine = GradeEngine()
    for turn in turns {
        let url = directory.appending(path: "turn-\(turn.label).mov")
        try await writeTestVideo(to: url, frameCount: 15, transform: turn.transform, colorForPixel: { _, x, y in
            switch (x < 32, y < 18) {
            case (true, true): (230, 26, 26)
            case (false, true): (26, 204, 26)
            case (true, false): (26, 26, 230)
            case (false, false): (204, 204, 26)
            }
        })
        let sources = [UnifySource(url: url, grade: Grade())]
        var options = draft(.slideshow)
        options.framing = .fit
        options.styling = .keepEdits
        options.transition = .cut
        let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
        let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: 0.1, engine: engine)
        // The portrait picture fills the middle of the square canvas.
        let samples = [(0.35, 0.75), (0.65, 0.75), (0.35, 0.25), (0.65, 0.25)].map { x, y in
            pixel(frame, x: x, y: y, engine: engine)
        }
        // The opening fade is half done here, so a lit channel reads about 0.4 and a dark one 0.05.
        #expect(samples.map { $0.map { $0 > 0.25 } } == turn.corners, "\(turn.label): \(samples)")
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyDecodesLimitedRangeLogClipsLikeTheirFullRangeTwin() async throws {
    let full = repository.appending(path: "Samples/Media/SLog3-Cine-MovingChart.mp4")
    let limited = repository.appending(path: "Samples/Fixtures/SLog3-Cine-MovingChart-TV.mp4")
    try #require(FileManager.default.isReadableFile(atPath: limited.path))
    let clip = try await UnifyClip(limited, timeline: TimelineEdits())
    #expect(clip.pixelSettings[kCVPixelBufferPixelFormatTypeKey as String]?.uint32Value
        == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)

    var grade = Grade()
    grade.input = .slog3Cine
    grade.rendering = .neutral
    grade.autoMode = .off
    var options = UnifyOptions(style: .slideshow)
    options.draft = true
    options.framing = .fit
    options.styling = .keepEdits
    options.transition = .cut
    options.maxClipSeconds = 3
    let engine = GradeEngine()
    func frame(_ url: URL) async throws -> CIImage {
        let sources = [UnifySource(url: url, grade: grade)]
        let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
        return try await Unify.frame(sources: sources, plan: plan, options: options, at: 1.5, engine: engine)
    }
    let reference = try await frame(full)
    let candidate = try await frame(limited)
    // The chart's top row of neutral patches.
    for x in [53.0, 160, 266, 373, 480, 586] {
        let expected = pixel(reference, x: x / 640, y: 300 / 360, engine: engine)
        let actual = pixel(candidate, x: x / 640, y: 300 / 360, engine: engine)
        #expect(zip(expected, actual).allSatisfy { abs($0 - $1) < 0.02 }, "patch at \(x): \(expected) vs \(actual)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyCardsAppearAtTheirPlannedTimes() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "green.png")
    try bandedStill(url, bands: [(0.1, 0.8, 0.2)])
    var options = draft(.slideshow)
    options.styling = .keepEdits
    options.motion = UnifyMotion.none
    options.transition = .cut
    options.photoSeconds = 2
    options.title = UnifyCard(title: "HELLO", seconds: 2)
    options.endCard = UnifyCard(title: "THE END", seconds: 2)
    let sources = [UnifySource(url: url)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments.map(\.kind) == [.title, .photo, .end])
    #expect(plan.segments.map(\.start) == [0, 2, 4] && abs(plan.duration - 6) < 1e-9)
    let engine = GradeEngine()
    func frame(_ time: Double) async throws -> CIImage {
        try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
    }
    // Text cards are white on black: their middle line carries white text and the corners stay black.
    for time in [1.2, 5.2] {
        let card = try await frame(time)
        #expect(rowMaximum(card, y: 0.5, engine: engine) > 0.6, "no card text at \(time)")
        #expect((pixel(card, x: 0.05, y: 0.05, engine: engine).max() ?? 1) < 0.02)
    }
    // The photo between them fills the frame with green, and the reel opens from black.
    let photo = pixel(try await frame(3), x: 0.5, y: 0.5, engine: engine)
    #expect(photo[1] > 0.5 && photo[0] < 0.3, "\(photo)")
    #expect(rowMaximum(try await frame(0.02), y: 0.5, engine: engine) < 0.05)
}

// MARK: Audio parity

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyNormalizesClipsAndKeepsTheUserGainOnTop() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let quiet = directory.appending(path: "quiet.mov")
    let loud = directory.appending(path: "loud.mov")
    try await toneClip(quiet, seconds: 2, audio: { 0.04 * Float(sin(2 * .pi * 1_000 * $0)) })
    try await toneClip(loud, seconds: 2, audio: { 0.5 * Float(sin(2 * .pi * 1_000 * $0)) })
    var quieter = Grade()
    quieter.audio.gainDB = -6
    var options = draft(.slideshow)
    options.transition = .cut
    options.audio.noiseReduction = 0
    let sources = [UnifySource(url: quiet), UnifySource(url: loud), UnifySource(url: loud, grade: quieter)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments.allSatisfy { $0.playsAudio })
    let samples = try await mixed(sources, plan: plan, options: options)
    let levels = plan.segments.map { tone(1_000, in: samples, from: $0.start + 0.5, to: $0.end - 0.5) }
    // Very different sources land at the same loudness; the user's −6 dB stays on top of that.
    #expect(levels[0] > 0.05 && abs(levels[0] / levels[1] - 1) < 0.1, "\(levels)")
    #expect(abs(levels[2] / levels[1] - 0.5) < 0.06, "\(levels)")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyKeepsClipAudioSampleAlignedThroughTheClipLimiter() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let clip = directory.appending(path: "click.mov")
    try await toneClip(clip, seconds: 2, pcm: true) { abs($0 - 1) < 0.5 / 48_000 ? 0.5 : 0 }
    var options = draft(.slideshow)
    options.transition = .cut
    options.audio.normalize = false
    options.audio.noiseReduction = 0
    var louder = Grade()
    louder.audio.gainDB = 3
    let sources = [UnifySource(url: clip, grade: louder)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments[0].playsAudio && plan.segments[0].start == 0)
    let samples = try await mixed(sources, plan: plan, options: options)
    let window = (Int(0.9 * 48_000)..<Int(1.1 * 48_000))
    let loudest = try #require(window.max { abs(samples[$0 * 2]) < abs(samples[$1 * 2]) })
    #expect(abs(loudest - 48_000) <= 1, "click at frame \(loudest)")
    #expect(abs(samples[loudest * 2] - 0.5 * Float(pow(10, 3.0 / 20))) < 0.02)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyBusLimiterHoldsTheCeilingWithoutShiftingTheSoundtrack() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try bandedStill(photo, bands: [(0.4, 0.5, 0.6)])
    // A full-scale tone, then a single click at exactly 2 s.
    let music = directory.appending(path: "music.wav")
    try wav(music, seconds: 3) { time in
        if time < 1.5 { return Float(sin(2 * .pi * 200 * time)) }
        return abs(time - 2) < 0.5 / 48_000 ? 0.5 : 0
    }
    var options = draft(.slideshow)
    options.photoSeconds = 3
    options.audio.soundtrack = music
    options.audio.soundtrackVolume = 1
    options.audio.fadeOutSeconds = 0
    let sources = [UnifySource(url: photo)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let samples = try await mixed(sources, plan: plan, options: options)
    let ceiling = Float(AudioLoudnessMeter.limiterCeilingLinear) + 1e-4
    #expect(samples.allSatisfy { abs($0) <= ceiling })
    #expect(tone(200, in: samples, from: 0.6, to: 1.4) > 0.8)
    // The look-ahead delay is compensated: the click lands on its own sample.
    let window = (Int(1.9 * 48_000)..<Int(2.1 * 48_000))
    let loudest = try #require(window.max { abs(samples[$0 * 2]) < abs(samples[$1 * 2]) })
    #expect(abs(loudest - 96_000) <= 1, "click at frame \(loudest)")
}

// MARK: Live playback

/// Three overlapping copies of a clip over a looping soundtrack, 2.8 seconds in all.
private func soundReel(in folder: URL) async throws -> (sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions) {
    let video = folder.appending(path: "clip.mov")
    try await toneClip(video, seconds: 1, pcm: true) { Float(0.15 * sin($0 * 440 * 2 * .pi)) }
    let music = folder.appending(path: "music.wav")
    try wav(music, seconds: 1) { Float(0.08 * sin($0 * 200 * 2 * .pi)) }
    var options = draft(.slideshow)
    options.fps = 30
    options.audio.soundtrack = music
    options.audio.clipAudio = .keep
    options.audio.noiseReduction = 0
    let item = UnifyItem(url: video, kind: .clip, width: 160, height: 96, duration: 1, fps: 30, hasAudio: true)
    var plan = try Unify.plan(items: [item, item, item], options: options)
    for index in plan.segments.indices {
        plan.segments[index].item = 0
        plan.segments[index].start = [0, 0.8, 1.8][index]
        plan.segments[index].duration = 1
        plan.segments[index].sourceStart = 0
        plan.segments[index].sourceDuration = 1
    }
    plan.segments[1].transition = .dissolve
    plan.segments[1].transitionSeconds = 0.2
    plan.segments[2].transition = .cut
    plan.segments[2].transitionSeconds = 0
    plan.frameCount = 84
    plan.duration = 2.8
    return ([UnifySource(url: video)], plan, options)
}

private func liveMix(_ reel: UnifyLiveReel, from seconds: Double) async throws -> (first: Int, samples: [Float]) {
    let configuration = reel.configuration
    let mixer = try await UnifyAudioMixer(live: configuration.sources, plan: configuration.plan,
                                          options: configuration.options, from: seconds)
    let levels = UnifyLiveLevels()
    let first = mixer.position
    var samples: [Float] = []
    while true {
        for segment in mixer.unopenedVoices(before: mixer.position + UnifyAudioMixer.chunkFrames) {
            let source = configuration.sources[try #require(segment.item)]
            let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
            mixer.openVoice(segment, clip: clip, gain: try await levels.gain(of: segment, in: reel))
        }
        guard let chunk = try mixer.next() else { return (first, samples) }
        samples += chunk
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyLiveSoundIsTheExportsFromAnyStart() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (sources, plan, options) = try await soundReel(in: folder)
    let export = try await mixed(sources, plan: plan, options: options)
    let reel = try UnifyLiveReel(sources: sources, plan: plan, options: options, revisions: [Data([1])],
                                 engine: GradeEngine())
    let whole = try await liveMix(reel, from: 0)
    #expect(whole.first == 0 && whole.samples == export)

    // From inside a dissolve, after it, and in the last shot.
    for start in [0.9, 1.9, 2.5] {
        let live = try await liveMix(reel, from: start)
        let wanted = Int(start * UnifyAudioMixer.rate) * 2
        try #require(live.first * 2 <= wanted && live.first * 2 + live.samples.count == export.count)
        let played = live.samples[(wanted - live.first * 2)...]
        let difference = zip(played, export[wanted...]).map { abs($0 - $1) }.max() ?? 1
        #expect(difference < 2e-3, "from \(start) s the sound is off by \(difference)")
        #expect(played.contains { abs($0) > 0.05 })
    }
}

/// A reel of `count` one-second photos in different colours.
private func photoReel(_ count: Int, in folder: URL) throws -> UnifyLiveReel {
    var options = draft(.slideshow)
    options.fps = 30
    options.photoSeconds = 1
    options.transition = .cut
    var sources: [UnifySource] = []
    for index in 0..<count {
        let url = folder.appending(path: "photo-\(index).png")
        try bandedStill(url, width: 64, height: 36, bands: [(Double(index % 2), 0.5, 0.2), (0.1, 0.4, 0.9)])
        sources.append(UnifySource(url: url))
    }
    let items = sources.map { UnifyItem(url: $0.url, kind: .photo, width: 64, height: 36) }
    return try UnifyLiveReel(sources: sources, plan: Unify.plan(items: items, options: options), options: options,
                             revisions: (0..<count).map { Data([UInt8($0)]) }, engine: GradeEngine())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyLivePicturesMatchTheRendererWithAndWithoutTheirCache() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    try await checkLivePictures(photoReel(2, in: folder), on: MediaReaderQueue("test.unify.live"))
}

private func checkLivePictures(_ reel: UnifyLiveReel, on queue: isolated MediaReaderQueue) async throws {
    let plan = reel.plan
    #expect(plan.width == 540 && plan.height == 540)
    let pool = try UnifyLiveRun.pool(width: plan.width, height: plan.height)
    func bytes(_ frame: Int, _ compositor: UnifyCompositor, on queue: isolated MediaReaderQueue) async throws -> Data {
        try await compositor.prepare(at: Double(frame) / Double(plan.fps), on: queue)
        let sample = try UnifyLiveRun.picture(compositor, frame: frame, from: pool)
        #expect(sample.presentationTimeStamp == CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(plan.fps)))
        let buffer = try #require(sample.imageBuffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var data = Data()
        for row in 0..<plan.height { data.append(Data(bytes: base + row * stride, count: plan.width * 4)) }
        return data
    }
    let store = UnifyPhotoCache.Store()
    let plain = UnifyCompositor(configuration: reel.configuration)
    let filling = UnifyCompositor(configuration: reel.configuration)
    filling.photos = UnifyPhotoCache(store, for: reel)
    let cached = UnifyCompositor(configuration: reel.configuration)
    cached.photos = UnifyPhotoCache(store, for: reel)
    let last = plan.frameCount - 5
    for frame in [12, last] {
        let expected = try await bytes(frame, plain, on: queue)
        let first = try await bytes(frame, filling, on: queue)
        let again = try await bytes(frame, cached, on: queue)
        #expect(first == expected)
        #expect(again == expected)
    }
    let photo = try #require(plan.segments.first)
    let key = try #require(filling.photos?.key(for: photo, item: 0, in: filling))
    #expect(cached.photos?.picture(for: key) != nil)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyLiveRunSkipsLatePicturesAndNeverSound() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let reel = try photoReel(2, in: folder)
    let middle = reel.plan.duration / 2
    let run = UnifyLiveRun(reel, from: 0, rate: 1)
    // A clock already halfway: pictures before it would be late.
    run.follow { middle }
    run.begin(photos: UnifyPhotoCache.Store(), levels: UnifyLiveLevels())
    defer { run.cancel() }
    var pictures: [Double] = []
    var heard = 0.0
    while !(run.pictures.hasEnded && run.pictures.count == 0 && run.sounds.hasEnded && run.sounds.count == 0) {
        try Task.checkCancellation()
        try #require(run.failure == nil)
        while let picture = run.pictures.pop() { pictures.append(picture.time) }
        while let sound = run.sounds.pop() {
            #expect(abs(sound.start - heard) < 1e-9)
            heard = sound.end
        }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(abs(heard - reel.plan.duration) < 1e-4)
    let firstPicture = try #require(pictures.first)
    #expect(firstPicture >= middle - 1e-6)
    #expect(pictures == pictures.sorted() && Set(pictures).count == pictures.count)
    let counts = run.takeCounts()
    #expect(counts.drawn == pictures.count && counts.drawn + counts.skipped == reel.plan.frameCount)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyLiveQueueHoldsItsProducerUntilThereIsRoom() async {
    let queue = UnifyLiveQueue<Int>(capacity: 2)
    queue.append(1)
    queue.append(2)
    let waiting = Task {
        await queue.waitForRoom()
        return queue.count
    }
    #expect(queue.pop(if: { $0 > 1 }) == nil)
    #expect(queue.pop() == 1)
    let left = await waiting.value
    #expect(left == 1)

    queue.append(3)
    let closing = Task { await queue.waitForRoom() }
    queue.close()
    await closing.value
    queue.append(4)
    #expect(queue.count == 0 && queue.pop() == nil)
}
