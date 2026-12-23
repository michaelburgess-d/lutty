@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

// Small reels, movies and sounds the Unify tests share. Pictures are 64×36.

/// Runs `body` with a new folder, and removes the folder afterwards.
func withScratchFolder<Result>(_ body: (URL) async throws -> Result) async throws -> Result {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

func scratchFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyUnify-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

func draftOptions(_ style: UnifyStyle = .slideshow) -> UnifyOptions {
    var options = UnifyOptions(style: style)
    options.draft = true
    options.canvas = .square1080
    options.framing = .fill
    return options
}

extension UnifyPlan {
    /// The same reel drawn very small, for tests that only need its timing, sound or files.
    var tiny: UnifyPlan {
        var plan = self
        plan.width = 64
        plan.height = 64
        return plan
    }
}

/// A PNG of horizontal bands (sRGB, bottom to top).
func writeBands(_ url: URL, width: Int = 64, height: Int = 48, _ bands: [(Double, Double, Double)]) throws {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bandHeight = CGFloat(height) / CGFloat(bands.count)
    for (index, color) in bands.enumerated() {
        context.setFillColor(CGColor(colorSpace: GradeEngine.sRGB, components: [color.0, color.1, color.2, 1])!)
        context.fill(CGRect(x: 0, y: CGFloat(index) * bandHeight, width: CGFloat(width), height: bandHeight + 1))
    }
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
}

/// Stereo float WAV at 48 kHz with the same value on both channels.
func writeWAV(_ url: URL, seconds: Double, sample: (Double) -> Float) throws {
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

func sine(_ frequency: Double, _ amplitude: Float) -> @Sendable (Double) -> Float {
    { amplitude * Float(sin(2 * .pi * frequency * $0)) }
}

/// One sound track of a generated movie, with the same value on every channel, sounding from `start` to `end` seconds.
struct MovieSound {
    var rate: Int32 = 48_000
    var channels = 1
    var start = 0.0
    var end: Double
    /// Uncompressed, so samples come back exactly.
    var pcm = false
    let sample: (Double) -> Float
}

/// A 64×36, 30 fps H.264 movie of `videoSeconds`, or none, with the given sound tracks in order.
func writeMovie(_ url: URL, videoSeconds: Double, sounds: [MovieSound]) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
    let (width, height) = (64, 36)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    let frames = Int((videoSeconds * 30).rounded())
    if frames > 0 {
        try #require(writer.canAdd(video))
        writer.add(video)
    }
    let formats = try sounds.map { sound in
        // More than two channels need a layout.
        let layout = kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(sound.channels)
        if sound.channels > 2, let layout = AVAudioChannelLayout(layoutTag: layout) {
            return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sound.rate), interleaved: true,
                                 channelLayout: layout)
        }
        return try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sound.rate),
                                          channels: AVAudioChannelCount(sound.channels), interleaved: true))
    }
    let inputs = zip(sounds, formats).map { sound, format in
        AVAssetWriterInput(mediaType: .audio, outputSettings: sound.pcm ? nil : [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: sound.channels,
            AVEncoderBitRateKey: 64_000 * sound.channels,
        ], sourceFormatHint: format.formatDescription)
    }
    for input in inputs {
        input.expectsMediaDataInRealTime = false
        try #require(writer.canAdd(input))
        writer.add(input)
    }
    try #require(writer.startWriting())
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)

    var frame = 0
    let ends = sounds.map { Int(($0.end * Double($0.rate)).rounded()) }
    var cursors = sounds.map { Int(($0.start * Double($0.rate)).rounded()) }
    var lastProgress = ContinuousClock.now
    while frame < frames || cursors != ends {
        try #require(writer.status == .writing)
        var progressed = false
        if frame < frames, video.isReadyForMoreMediaData {
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                memset(base, 0x80, CVPixelBufferGetBytesPerRow(pixels) * height)
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
            frame += 1
            if frame == frames { video.markAsFinished() }
            progressed = true
        }
        for index in inputs.indices where cursors[index] < ends[index] && inputs[index].isReadyForMoreMediaData {
            let sound = sounds[index]
            let first = cursors[index]
            let count = min(4_096, ends[index] - first)
            let values = (0..<count).flatMap { offset in
                repeatElement(sound.sample(Double(first + offset) / Double(sound.rate)), count: sound.channels)
            }
            let size = values.count * MemoryLayout<Float>.size
            var storage: CMBlockBuffer?
            try #require(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
                blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size,
                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &storage) == noErr)
            let block = try #require(storage)
            let copied = values.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                              dataLength: size)
            }
            try #require(copied == noErr)
            var sample: CMSampleBuffer?
            try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block,
                formatDescription: formats[index].formatDescription, sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: sound.rate),
                packetDescriptions: nil, sampleBufferOut: &sample) == noErr)
            try #require(inputs[index].append(try #require(sample)))
            cursors[index] += count
            if cursors[index] == ends[index] { inputs[index].markAsFinished() }
            progressed = true
        }
        if progressed {
            lastProgress = ContinuousClock.now
        } else {
            try #require(ContinuousClock.now - lastProgress < .seconds(5), "fixture writer stalled")
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    await writer.finishWriting()
    try #require(writer.status == .completed)
}

/// The whole sound of a movie as 48 kHz stereo, placed by presentation time.
func decodedStereo(_ url: URL) async throws -> [Float] {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    try #require(!tracks.isEmpty)
    let reader = try UnifyPCMReader(asset: asset, tracks: tracks, rate: 48_000, channels: 2)
    var samples: [Float] = []
    while let chunk = try reader.next() {
        let start = max(0, Int((chunk.start * 48_000).rounded())) * 2
        if samples.count < start { samples += [Float](repeating: 0, count: start - samples.count) }
        samples += chunk.samples
    }
    return samples
}

/// The mixer's own output before AAC encoding: exactly what the render hands its audio writer.
func mixedPCM(_ sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions) async throws -> [Float] {
    let mixer = try await UnifyAudioMixer(sources: sources, plan: plan, options: options, progress: nil)
    var samples: [Float] = []
    while let chunk = try mixer.next() { samples += chunk }
    #expect(samples.count == mixer.totalFrames * 2)
    return samples
}

/// Amplitude of one frequency in one channel of interleaved 48 kHz stereo (Goertzel).
func toneLevel(_ frequency: Double, in samples: [Float], channel: Int = 0, from start: Double, to end: Double) -> Double {
    let first = max(0, Int((start * 48_000).rounded()))
    let last = min(samples.count / 2, Int((end * 48_000).rounded()))
    guard last > first else { return 0 }
    let coefficient = 2 * cos(2 * .pi * frequency / 48_000)
    var (previous, earlier) = (0.0, 0.0)
    for index in first..<last {
        let value = Double(samples[index * 2 + channel]) + coefficient * previous - earlier
        earlier = previous
        previous = value
    }
    let power = previous * previous + earlier * earlier - coefficient * previous * earlier
    return 2 * sqrt(max(0, power)) / Double(last - first)
}
