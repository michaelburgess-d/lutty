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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyNightVibeMakesBrightMediaDarkAndMonochrome() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "beach.png")
    try bandedStill(url, bands: [(0.95, 0.85, 0.6), (0.6, 0.85, 1), (0.9, 0.95, 1)])
    let sources = [UnifySource(url: url)]
    let options = draft(.nightVibe)
    let items = try await Unify.analyze(sources)
    let plan = try Unify.plan(items: items, options: options)
    #expect(items[0].brightness == .bright && plan.segments[0].lookTitle == StockLook.starkMono.title)
    let engine = GradeEngine()
    let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: plan.duration / 2, engine: engine)
    let lumas = [0.2, 0.5, 0.8].map { luma(pixel(frame, x: 0.5, y: $0, engine: engine)) }
    for y in [0.2, 0.5, 0.8] {
        let rgb = pixel(frame, x: 0.5, y: y, engine: engine)
        #expect((rgb.max() ?? 0) - (rgb.min() ?? 0) < 0.03)
    }
    #expect(Double(lumas.reduce(0, +)) / 3 < items[0].meanLuma - 0.15, "\(lumas) vs source \(items[0].meanLuma)")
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyLayersVibeEQOnTopOfPerChannelOverrides() {
    var base = AudioEdits()
    base.bassDB = 2
    base.setEQGain(-4, for: .bass, channel: .left)
    base.trebleDB = 11
    var vibe = AudioEdits()
    vibe.bassDB = 3
    vibe.trebleDB = 2
    vibe.noiseReduction = 0.3
    let edits = UnifyAudioMixer.combined(base, vibe)
    #expect(edits.eqGain(for: .bass, channel: .both) == 5)
    #expect(edits.eqGain(for: .bass, channel: .left) == -1)
    #expect(edits.eqGain(for: .bass, channel: .right) == 5)
    #expect(edits.eqGain(for: .treble, channel: .left) == 12 && edits.eqGain(for: .treble, channel: .right) == 12)
    #expect(edits.noiseReduction == 0.3 && !edits.normalizeLoudness)
}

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

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyLoopsTheSoundtrackWithoutAClickAtTheJoin() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try bandedStill(photo, bands: [(0.4, 0.5, 0.6)])
    // 100.5 cycles: the track ends at the opposite peak from where it starts.
    let music = directory.appending(path: "loop.wav")
    try wav(music, seconds: 0.5025) { 0.3 * Float(cos(2 * .pi * 200 * $0)) }
    var options = draft(.slideshow)
    options.photoSeconds = 3
    options.audio.soundtrack = music
    options.audio.soundtrackVolume = 1
    let sources = [UnifySource(url: photo)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let samples = try await mixed(sources, plan: plan, options: options)
    var largest: Float = 0
    for frame in Int(0.4 * 48_000)..<Int(2.4 * 48_000) {
        largest = max(largest, abs(samples[frame * 2] - samples[(frame - 1) * 2]))
    }
    // A 200 Hz tone at 0.3 moves at most about 0.008 per sample; an unfaded join would jump about 0.6.
    #expect(largest < 0.03, "largest step \(largest)")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyAudioTrimStartsTheClipWhereTheSoundStarts() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let talking = directory.appending(path: "late.mov")
    try await toneClip(talking, seconds: 3, audio: { $0 < 1.2 ? 0 : 0.3 * Float(sin(2 * .pi * 1_000 * $0)) })
    var options = draft(.slideshow)
    options.trim = .init(mode: .audio)
    options.transition = .cut
    options.audio.noiseReduction = 0
    let sources = [UnifySource(url: talking)]
    let project = try await Unify.prepare(sources, options: options)
    let segment = project.plan.segments[0]
    #expect(abs((segment.sourceStart ?? 0) - 1.05) < 0.06, "\(segment)")
    let output = directory.appending(path: "trimmed.mp4")
    _ = try await Unify.render(sources: sources, plan: project.plan, options: options, to: output)
    let samples = try await decoded(output)
    // The tone is already playing a quarter second into the reel.
    #expect(tone(1_000, in: samples, from: 0.25, to: 0.6) > 0.05)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyBeatSyncFallsBackEndToEndAndStillRenders() async throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    var sources: [UnifySource] = []
    for index in 0..<2 {
        let url = directory.appending(path: "photo\(index).png")
        try bandedStill(url, bands: [(0.3 + 0.3 * Double(index), 0.4, 0.5)])
        sources.append(UnifySource(url: url))
    }
    let options = draft(.beatSync)
    let missing = try await Unify.prepare(sources, options: options)
    #expect(!missing.plan.beatSynced && missing.plan.warnings.contains("Beat Sync needs a soundtrack. Using regular pacing."))

    let silence = directory.appending(path: "silence.wav")
    try wav(silence, seconds: 3) { _ in 0 }
    var silent = options
    silent.audio.soundtrack = silence
    let project = try await Unify.prepare(sources, options: silent)
    #expect(!project.plan.beatSynced && project.plan.tempo == nil)
    #expect(project.plan.warnings.contains("No steady beat was found in the soundtrack. Using regular pacing."))
    #expect(project.plan.segments.map(\.duration) == [2, 2])
    let output = directory.appending(path: "fallback.mp4")
    let result = try await Unify.render(sources: sources, plan: project.plan, options: silent, to: output)
    #expect(result.hasAudio && abs(result.duration - project.plan.duration) < 1e-9)
}


@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyIndexedAudioMatchesScanAcrossOverlapCutAndEnd() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appending(path: "clip.mov")
    try await toneClip(video, seconds: 1, pcm: true) { Float(0.15 * sin($0 * 440 * 2 * .pi)) }
    let music = folder.appending(path: "music.wav")
    try wav(music, seconds: 1) { Float(0.08 * sin($0 * 200 * 2 * .pi)) }
    let sources = [UnifySource(url: video)]
    var options = draft(.slideshow)
    options.audio.soundtrack = music
    options.audio.clipAudio = .keep
    options.audio.normalize = false
    options.audio.duck = true
    let item = UnifyItem(url: video, kind: .clip, width: 160, height: 96, duration: 1, fps: 30, hasAudio: true)
    var plan = try Unify.plan(items: [item, item, item], options: options)
    for index in plan.segments.indices { plan.segments[index].item = 0 }
    plan.segments[1].start = 0.75
    plan.segments[1].transition = .dissolve
    plan.segments[1].transitionSeconds = 0.25
    plan.segments[2].start = 1.75
    plan.segments[2].transition = .cut
    plan.segments[2].transitionSeconds = 0
    plan.duration = 2.75
    #expect(plan.hasOrderedBoundaries)
    let indexed = try await mixed(sources, plan: plan, options: options)

    // A legacy out-of-order silent segment selects the full scan without changing the clip voices.
    var scan = plan
    var silent = plan.segments[2]
    silent.index = 3
    silent.start = 0
    silent.playsAudio = false
    scan.segments.append(silent)
    #expect(!scan.hasOrderedBoundaries)
    let reference = try await mixed(sources, plan: scan, options: options)
    #expect(indexed == reference)
    #expect(indexed.contains { abs($0) > 0.02 })
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyIndexedFramesMatchScanAcrossOverlapCutAndEnd() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    var items: [UnifyItem] = []
    for (index, color) in [(1.0, 0.0, 0.0), (0, 1, 0), (0, 0, 1)].enumerated() {
        let photo = folder.appending(path: "photo-\(index).png")
        try bandedStill(photo, width: 64, height: 36, bands: [color])
        items.append(UnifyItem(url: photo, kind: .photo, width: 64, height: 36))
    }
    let sources = items.map { UnifySource(url: $0.url) }
    var options = draft(.slideshow)
    options.styling = .keepEdits
    options.photoSeconds = 1
    options.transition = .cut
    var indexed = try Unify.plan(items: items, options: options)
    indexed.width = 64
    indexed.height = 36
    indexed.segments[0].duration = 1.25
    indexed.segments[1].transition = .dissolve
    indexed.segments[1].transitionSeconds = 0.25
    #expect(indexed.hasOrderedBoundaries)

    var scan = indexed
    var past = indexed.segments[2]
    past.index = 3
    past.start = 0
    past.duration = 0.1
    scan.segments.append(past)
    #expect(!scan.hasOrderedBoundaries)

    let engine = GradeEngine()
    for time in [1.125, 2, indexed.duration, 1] {
        let frame = try await Unify.frame(sources: sources, plan: indexed, options: options, at: time, engine: engine)
        let reference = try await Unify.frame(sources: sources, plan: scan, options: options, at: time, engine: engine)
        let actual = pixel(frame, x: 0.5, y: 0.5, engine: engine)
        #expect(actual == pixel(reference, x: 0.5, y: 0.5, engine: engine))
        #expect(actual.contains { $0 > 0.05 })
    }
}


private func posterBytes(_ image: CGImage) throws -> Data {
    let rowBytes = image.width * 4
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: rowBytes, space: GradeEngine.sRGB,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: try #require(context.data), count: rowBytes * image.height)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPreparedPosterValidatesSourcesAndUsesNewOptions() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appending(path: "photo.png")
    try bandedStill(photo, width: 64, height: 36, bands: [(1, 0, 0)])
    let items = [UnifyItem(url: photo, kind: .photo, width: 64, height: 36)]
    let sources = [UnifySource(url: photo)]
    var options = draft(.slideshow)
    options.styling = .keepEdits
    var plan = try Unify.plan(items: items, options: options)
    plan.width = 64
    plan.height = 64
    let engine = GradeEngine()
    let time = plan.posterTime(for: 0)
    let fill = try await UnifyPosterRenderer(sources: sources, plan: plan, options: options, engine: engine)
    let stamp = try JSONEncoder().encode(#require(UnifyFileFingerprint.resolved(photo)))
    let fillKeys = UnifyPosterRenderer.cacheKeys(plan: plan, options: options, sourceFingerprints: [stamp])
    #expect(fillKeys == UnifyPosterRenderer.cacheKeys(plan: plan, options: options, sourceFingerprints: [stamp]))

    options.framing = .fit
    let fitKeys = UnifyPosterRenderer.cacheKeys(plan: plan, options: options, sourceFingerprints: [stamp])
    #expect(fillKeys != fitKeys)
    let fit = try await UnifyPosterRenderer(sources: sources, plan: plan, options: options, engine: engine)
    let full = try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
    let expected = try #require(UnifyPosterRenderer.rasterize(full, longEdge: 320, engine: engine))
    let fitImage = try #require(try await fit.poster(at: time))
    let fillImage = try #require(try await fill.poster(at: time))
    #expect(try posterBytes(fitImage) == posterBytes(expected))
    #expect(try posterBytes(fillImage) != posterBytes(fitImage))

    // Even an existing file at a different path cannot be used for this segment.
    let wrongPhoto = folder.appending(path: "other.png")
    try bandedStill(wrongPhoto, width: 64, height: 36, bands: [(0, 0, 1)])
    let mismatch = try await #require(throws: LuttyError.self) {
        try await UnifyPosterRenderer(sources: [UnifySource(url: wrongPhoto)], plan: plan, options: options, engine: engine)
    }
    #expect(mismatch.localizedDescription.contains("does not match the sources"))

    // Replacing a source at the same path must miss the workspace's poster cache.
    try FileManager.default.removeItem(at: photo)
    try FileManager.default.moveItem(at: wrongPhoto, to: photo)
    let replacementStamp = try JSONEncoder().encode(#require(UnifyFileFingerprint.resolved(photo)))
    #expect(fitKeys != UnifyPosterRenderer.cacheKeys(plan: plan, options: options, sourceFingerprints: [replacementStamp]))
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyPreparedPosterMatchesFreshClipSeeks() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clip = folder.appending(path: "seek.mov")
    try await toneClip(clip, seconds: 1, pcm: true, picture: { frame in
        frame < 15 ? CIColor(red: 1, green: 0, blue: 0) : CIColor(red: 0, green: 0, blue: 1)
    }) { _ in 0 }
    var options = draft(.slideshow)
    options.styling = .keepEdits
    let item = UnifyItem(url: clip, kind: .clip, width: 160, height: 96, duration: 1, fps: 30, hasAudio: true)
    var plan = try Unify.plan(items: [item], options: options)
    plan.width = 64
    plan.height = 36
    let sources = [UnifySource(url: clip)]
    let engine = GradeEngine()
    let renderer = try await UnifyPosterRenderer(sources: sources, plan: plan, options: options, engine: engine)
    var actual: [Data] = []
    for time in [0.75, 0.15, 0.5, 0.15, 0.99, 0.02] {
        let rendered = try #require(try await renderer.poster(at: time))
        let single = try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
        let expected = try #require(UnifyPosterRenderer.rasterize(single, longEdge: 320, engine: engine))
        let bytes = try posterBytes(rendered)
        #expect(bytes == (try posterBytes(expected)))
        actual.append(bytes)
    }
    #expect(actual[0] != actual[1], "The fixture must show different pixels on a backward seek")
    #expect(actual[1] == actual[3])
}

@Test(.fastTest, .timeLimit(.minutes(4))) func unifyThousandUncachedPostersCountProductionWork() async throws {
    guard ProcessInfo.processInfo.environment["LUTTY_UNIFY_TIMELINE_BENCHMARK"] == "1" else { return }
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appending(path: "photo.png")
    try bandedStill(photo, width: 64, height: 36, bands: [(1, 0, 0)])
    let item = UnifyItem(url: photo, kind: .photo, width: 64, height: 36)
    var options = draft(.slideshow)
    options.styling = .keepEdits
    options.photoSeconds = 1
    options.transition = .cut
    var plan = try Unify.plan(items: Array(repeating: item, count: 1_000), options: options)
    plan.width = 64
    plan.height = 36
    // Reuse one source file without changing the number of segment validations or poster requests.
    plan.segments = plan.segments.map { segment in
        var result = segment
        result.item = 0
        return result
    }
    try #require(plan.segments.count == 1_000 && plan.hasOrderedBoundaries)
    let counts = OSAllocatedUnfairLock(initialState: (validations: 0, segments: 0, probes: 0, candidates: 0))
    let sources = [UnifySource(url: photo)]
    let engine = GradeEngine()
    let seeks = plan.segments.indices.map { plan.posterTime(for: $0) }
        + [899.2, 1.25, 735.125, 0.25, 500.625, 10.5]
    try await UnifyTimelineWork.$observe.withValue({ event in
        counts.withLock { work in
            switch event {
            case .validation: work.validations += 1
            case .validatedSegment: work.segments += 1
            case let .pictureBoundaryProbes(count): work.probes += count
            case let .pictureCandidates(count): work.candidates += count
            case .advance: break
            }
        }
    }) {
        let renderer = try await UnifyPosterRenderer(sources: sources, plan: plan, options: options, engine: engine)
        for time in seeks {
            let image = try await renderer.poster(at: time)
            try #require(image?.width == 64 && image?.height == 36)
        }
    }
    let work = counts.withLock { $0 }
    #expect(work.validations == 1 && work.segments == 1_000)
    #expect(work.candidates >= seeks.count && work.candidates <= 2 * seeks.count)
    #expect(work.probes > 0 && work.probes <= 11 * seeks.count)
    print("Unify \(seeks.count) uncached posters: \(work.validations) validation, \(work.segments) segments, \(work.probes) boundary probes, \(work.candidates) picture candidates")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(4))) func unifyThousandClipMixCountsProductionWindows() async throws {
    guard ProcessInfo.processInfo.environment["LUTTY_UNIFY_TIMELINE_BENCHMARK"] == "1" else { return }
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clip = folder.appending(path: "mix.mov")
    try await toneClip(clip, seconds: 1, pcm: true) { Float(0.15 * sin($0 * 440 * 2 * .pi)) }
    var options = draft(.slideshow)
    options.audio.clipAudio = .keep
    options.audio.normalize = false
    options.audio.noiseReduction = 0
    options.transition = .cut
    let item = UnifyItem(url: clip, kind: .clip, width: 160, height: 96, duration: 1, fps: 30, hasAudio: true)
    var plan = try Unify.plan(items: [item], options: options)
    let template = try #require(plan.segments.first)
    let count = 1_000
    let step = 1 / Double(plan.fps)
    plan.segments = (0..<count).map { index in
        var segment = template
        segment.index = index
        segment.start = Double(index) * step
        segment.duration = step
        segment.sourceDuration = step
        return segment
    }
    plan.frameCount = count
    plan.duration = Double(count) * step
    try #require(plan.hasOrderedBoundaries && template.playsAudio)
    let mixer = try await UnifyAudioMixer(sources: [UnifySource(url: clip)], plan: plan, options: options, progress: nil)
    let advances = OSAllocatedUnfairLock(initialState: [(index: Int, probes: Int)]())
    var blocks = 0
    var samples = 0
    var hasSignal = false
    try UnifyTimelineWork.$observe.withValue({ event in
        if case let .advance(index, probes) = event {
            advances.withLock { $0.append((index, probes)) }
        }
    }) {
        while let chunk = try mixer.next() {
            blocks += 1
            samples += chunk.count
            hasSignal = hasSignal || chunk.contains { abs($0) > 0.02 }
        }
    }
    let windows = advances.withLock { $0 }
    // Each actual mix pass advances its start and end boundaries in this order. A soundtrack is absent,
    // so the two ducking cursors make no calls. The first pass primes the limiter.
    try #require(windows.count == 2 * (blocks + 1))
    #expect(windows[windows.count - 2].index == count)
    var candidates = 0
    for index in stride(from: 0, to: windows.count, by: 2) {
        let width = windows[index].index - windows[index + 1].index
        #expect((0...5).contains(width))
        candidates += width
    }
    let probes = windows.reduce(0) { $0 + $1.probes }
    #expect(probes <= 2 * count + windows.count)
    #expect(candidates >= count && candidates <= 5 * (blocks + 1))
    #expect(hasSignal && samples == mixer.totalFrames * 2)
    print("Unify \(count) clip segments, \(blocks) output blocks: \(probes) mix boundary probes, \(candidates) clip candidates")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyVerifiedDraftIsRemovedWhenAdoptionCannotAppend() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appending(path: "photo.png")
    try bandedStill(photo, width: 64, height: 36, bands: [(1, 0, 0)])
    var options = draft(.slideshow)
    options.photoSeconds = 1
    let item = UnifyItem(url: photo, kind: .photo, width: 64, height: 36)
    var plan = try Unify.plan(items: [item], options: options)
    plan.width = 64
    plan.height = 36
    let store = try UnifyDraftStore(root: folder.appending(path: "drafts"))
    let output = store.newDraftURL()
    let rendered = try await Unify.renderVerified(sources: [UnifySource(url: photo)], plan: plan, options: options,
                                                  to: output)
    #expect(UnifyFileIdentity.regularFile(at: output) == rendered.identity)
    let error = try #require(throws: NSError.self) {
        try store.adopt(rendered.result.url, identity: rendered.identity) { _, _, _ in
            errno = ENOSPC
            return -1
        }
    }
    #expect(error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
    #expect(!FileManager.default.fileExists(atPath: output.path))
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyAnEditKeepsTheShotBeingWatched() throws {
    var options = UnifyOptions(style: .slideshow)
    options.fps = 30
    options.photoSeconds = 1
    options.transition = .cut
    func plan(_ names: [String]) throws -> UnifyPlan {
        try Unify.plan(items: names.map {
            UnifyItem(url: URL(fileURLWithPath: "/\($0).jpg"), kind: .photo, width: 64, height: 36)
        }, options: options)
    }
    let earlier = try plan(["a", "b", "a"])
    let later = try plan(["c", "a", "b", "a"])
    for (index, moved) in [(0, 1), (1, 2), (2, 3)] {
        let time = earlier.segments[index].start + 0.4
        #expect(abs(later.time(following: time, in: earlier) - later.segments[moved].start - 0.4) < 1e-6)
    }
    // The shot has gone: the time stays, inside the shorter reel.
    let shorter = try plan(["c"])
    let end = earlier.duration - 0.1
    #expect(abs(shorter.time(following: end, in: earlier) - (shorter.duration - 1.0 / 30)) < 1e-6)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyNamesTheEditThatKeepsAClipOut() async throws {
    let missing = URL(fileURLWithPath: "/missing.mov")
    let duration = CMTime(value: 4, timescale: 1)
    func refusal(_ timeline: TimelineEdits) async throws -> String {
        let error = try await #require(throws: LuttyError.self) { _ = try await UnifyClip(missing, timeline: timeline) }
        return error.localizedDescription
    }
    let double = try #require(RationalRate(numerator: 2, denominator: 1))
    var faster = TimelineEdits()
    _ = faster.split(at: 2, sourceDuration: 4)
    let shot = try #require(faster.segments(sourceDuration: 4).first)
    var silent = faster
    let sped = faster.setSpeed(segmentID: shot.id, rate: double, sourceDuration: duration)
    try #require(sped)
    let speed = try await refusal(faster)
    #expect(speed.contains("a speed change"))
    let unit = try #require(RationalRate(numerator: 1, denominator: 1))
    let muting = silent.setSpeed(segmentID: shot.id, rate: unit, audioMode: .mute, sourceDuration: duration)
    try #require(muting)
    let muted = try await refusal(silent)
    #expect(muted.contains("a shot set to Silent"))
}
