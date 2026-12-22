@preconcurrency import AVFoundation
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyUnify

// MARK: Fixtures

private func loopDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyUnifyLoop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

/// One mono AAC track of a generated fixture at its own native rate, sounding from `start` to `end` seconds.
private struct FixtureTrack {
    let rate: Int32
    let start: Double
    let end: Double
    let sample: (Double) -> Float
}

/// A tiny 64×36, 30 fps H.264 movie of `videoSeconds` with the given audio tracks, written in track order.
private func writeFixture(_ url: URL, videoSeconds: Double, tracks: [FixtureTrack]) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
    let width = 64
    let height = 36
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    try #require(writer.canAdd(video))
    writer.add(video)
    let formats = try tracks.map { track in
        try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(track.rate),
                                   channels: 1, interleaved: true))
    }
    let inputs = formats.map { format in
        AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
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

    let frames = Int((videoSeconds * 30).rounded())
    var frame = 0
    let ends = tracks.map { Int(($0.end * Double($0.rate)).rounded()) }
    var cursors = tracks.map { Int(($0.start * Double($0.rate)).rounded()) }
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
            let track = tracks[index]
            let first = cursors[index]
            let count = min(4_096, ends[index] - first)
            let values = (0..<count).map { track.sample(Double(first + $0) / Double(track.rate)) }
            let size = count * MemoryLayout<Float>.size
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
                presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: track.rate),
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

/// Stereo float WAV at 48 kHz with the same value on both channels.
private func stereoWAV(_ url: URL, seconds: Double, sample: (Double) -> Float) throws {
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
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
}

/// A 64×36 PNG of one colour.
private func photo(_ url: URL, level: Double) throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(try #require(CGColor(colorSpace: space, components: [level, 0.5, 1 - level, 1])))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
}

/// A decaying kick and click on every 120 BPM beat from 0.1 s.
private func click(_ time: Double) -> Float {
    guard time >= 0.1 else { return 0 }
    let phase = (time - 0.1).truncatingRemainder(dividingBy: 0.5)
    guard phase < 0.08 else { return 0 }
    return Float(exp(-phase * 60) * (0.3 * sin(2 * .pi * 70 * phase) + 0.15 * sin(2 * .pi * 2_500 * phase)))
}

/// A short 3 kHz tick on the same beat grid.
private func tick(_ time: Double) -> Float {
    guard time >= 0.1 else { return 0 }
    let phase = (time - 0.1).truncatingRemainder(dividingBy: 0.5)
    guard phase < 0.03 else { return 0 }
    return Float(0.15 * exp(-phase * 150) * sin(2 * .pi * 3_000 * phase))
}

/// The whole rendered audio track as 48 kHz stereo, placed by presentation time.
private func decodedStereo(_ url: URL, on queue: isolated MediaReaderQueue) async throws -> [Float] {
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
private func mixedPCM(_ sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions,
                      on queue: isolated MediaReaderQueue) async throws -> [Float] {
    let mixer = try await UnifyAudioMixer(sources: sources, plan: plan, options: options, progress: nil)
    var samples: [Float] = []
    while let chunk = try mixer.next() { samples += chunk }
    return samples
}

/// Amplitude of one frequency in one channel of interleaved stereo (Goertzel).
private func level(_ frequency: Double, in samples: [Float], channel: Int, from start: Double, to end: Double) -> Double {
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

/// Click onsets in interleaved stereo: the first 1 ms frame of first-difference energy that passes 5 % of the
/// loudest frame and 30 % of the loudest frame in the next 30 ms, at least 0.25 s after the previous onset.
/// The difference removes the low hum, and the local test skips any codec pre-echo before a transient.
private func clickOnsets(_ samples: [Float]) -> [Double] {
    let frames = samples.count / 2
    let hop = 48
    guard frames > hop + 1 else { return [] }
    let energy: [Double] = stride(from: 1, to: frames - hop, by: hop).map { start in
        var sum = 0.0
        for frame in start..<(start + hop) {
            let difference = Double(samples[frame * 2] - samples[(frame - 1) * 2])
            sum += difference * difference
        }
        return sum
    }
    let floor = (energy.max() ?? 0) * 0.05
    var onsets: [Double] = []
    var last = -Double.infinity
    for index in energy.indices where energy[index] > floor {
        let time = Double(1 + index * hop) / 48_000
        guard time - last > 0.25 else { continue }
        let local = energy[index..<min(energy.count, index + 30)].max() ?? 0
        guard energy[index] >= 0.3 * local else { continue }
        onsets.append(time)
        last = time
    }
    return onsets
}

// MARK: Shared loop period

@Test(.fastTest, .timeLimit(.minutes(1))) func unifySoundtrackLoopStartsEachPassOnTheExactPeriod() throws {
    // 145 529 samples at 44.1 kHz is not a whole number of 48 kHz frames, so rounding once per pass would drift.
    let loop = try UnifySoundtrackLoop(period: CMTime(value: 145_529, timescale: 44_100))
    for pass in [0, 1, 2, 3, 7, 100, 1_000, 25_000] {
        let numerator = pass * 145_529 * 480
        let exact = (2 * numerator + 441) / (2 * 441)
        #expect(loop.startFrame(ofPass: pass, rate: 48_000) == exact, "pass \(pass)")
    }
    let perPass = loop.startFrame(ofPass: 1, rate: 48_000)
    #expect(1_000 * perPass != loop.startFrame(ofPass: 1_000, rate: 48_000))
    #expect(try UnifySoundtrackLoop(period: CMTime(value: 167_580, timescale: 44_100)).startFrame(ofPass: 2, rate: 48_000)
        == 364_800)
    #expect(throws: LuttyError.self) { try UnifySoundtrackLoop(period: .zero) }
    #expect(throws: LuttyError.self) { try UnifySoundtrackLoop(period: .positiveInfinity) }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifySoundtrackLoopsOnItsAudiblePeriodWhenPictureOutlastsSound() async throws {
    try await checkAudibleLoop(on: MediaReaderQueue("test.unify.loop"))
}

private func checkAudibleLoop(on queue: isolated MediaReaderQueue) async throws {
    let directory = try loopDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // 120 BPM clicks from 0.1 s with a quiet 200 Hz hum at 44.1 kHz, ending at 3.8 s: off the 0.5 s click grid,
    // so the loop shifts the grid. A second, 48 kHz track starts late at 1.2 s and ends early at 3.4 s with
    // ticks on the same beats. The picture runs to 5 s, so the container outlasts the sound.
    let music = directory.appending(path: "off-grid.mov")
    try await writeFixture(music, videoSeconds: 5, tracks: [
        FixtureTrack(rate: 44_100, start: 0, end: 3.8) { 0.05 * Float(sin(2 * .pi * 200 * $0)) + click($0) },
        FixtureTrack(rate: 48_000, start: 1.2, end: 3.4) { tick($0) },
    ])
    let asset = AVURLAsset(url: music)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let container = try await asset.load(.duration)
    try #require(tracks.count == 2)
    var trackEnds: [CMTime] = []
    for track in tracks { trackEnds.append(try await track.load(.timeRange).end) }
    let loop = try await UnifySoundtrackLoop(tracks: tracks, container: container)
    #expect(loop.period == trackEnds.max())
    #expect(abs(loop.period.seconds - 3.8) < 0.005)
    #expect(container.seconds > loop.period.seconds + 1)
    let period = loop.period.seconds

    var sources: [UnifySource] = []
    for index in 0..<5 {
        let url = directory.appending(path: "photo\(index).png")
        try photo(url, level: 0.2 + 0.15 * Double(index))
        sources.append(UnifySource(url: url))
    }
    var options = UnifyOptions(style: .beatSync)
    options.draft = true
    options.canvas = .square1080
    options.framing = .fill
    options.fps = 24
    options.photoSeconds = 2
    options.audio.soundtrack = music
    options.audio.soundtrackVolume = 1
    options.audio.duck = false
    options.audio.fadeOutSeconds = 0.5

    // The CLI plans through `prepare`. The app validates, analyzes and plans in separate steps. Both must agree.
    let project = try await Unify.prepare(sources, options: options)
    try await Unify.validateSoundtrack(music)
    let analyzed = try await Unify.analyzeSoundtrack(music)
    let soundtrack = try #require(project.soundtrack)
    #expect(analyzed == soundtrack)
    let appPlan = try Unify.plan(items: project.items, options: options, soundtrack: analyzed)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    #expect(try encoder.encode(appPlan) == encoder.encode(project.plan))

    // Analysis reports the audible loop, not the container, and its beats stop inside it.
    #expect(soundtrack.duration == period)
    #expect(abs((soundtrack.tempo ?? 0) - 120) <= 2)
    try #require(!soundtrack.beats.isEmpty)
    #expect(soundtrack.beats.allSatisfy { $0 < period })
    let plan = project.plan
    try #require(plan.beatSynced)
    try #require(plan.duration > 2 * period + 0.6, "the plan must cross two loop joins")
    var grid: [Double] = []
    var pass = 0.0
    while (grid.last ?? 0) < plan.duration + 1 {
        grid += soundtrack.beats.map { $0 + pass * period }
        pass += 1
    }
    for segment in plan.segments.dropFirst() {
        #expect(grid.contains { abs($0 - segment.start) <= 0.5 / Double(options.fps) }, "cut at \(segment.start)")
    }

    // The exact render path: planned beats against the clicks decoded from the finished movie.
    let output = directory.appending(path: "loop.mp4")
    _ = try await Unify.render(sources: sources, plan: plan, options: options, to: output)
    let decoded = try await decodedStereo(output, on: queue)
    let hop = Double(UnifyBeatTracker.hop) / UnifyBeatTracker.rate
    let onsets = clickOnsets(decoded)
    let window = 0.45...(plan.duration - options.audio.fadeOutSeconds - 0.1)
    let planned = grid.filter { window.contains($0) }
    try #require(planned.count >= 10 && onsets.count >= 10, "\(planned.count) beats, \(onsets.count) clicks")
    let deltas = planned.map { time in
        time - (onsets.min { abs($0 - time) < abs($1 - time) } ?? .infinity)
    }
    // Beat analysis reports a beat a fixed few milliseconds from the click; that offset must not change by loop.
    let bias = deltas.sorted()[deltas.count / 2]
    #expect(abs(bias) <= 0.035)
    for (time, delta) in zip(planned, deltas) {
        #expect(abs(delta - bias) <= hop, "planned beat \(time) s is \(delta - bias) s from its decoded click")
    }
    for onset in onsets where window.contains(onset) {
        // The analysis can omit a beat right at the start of a pass; any other click must be a planned beat.
        guard onset.truncatingRemainder(dividingBy: period) > 0.3 else { continue }
        #expect(grid.contains { abs($0 - bias - onset) <= hop }, "decoded click at \(onset) s is off the planned grid")
    }

    // Both seams in the mixer's own output: equal-power ramps on each side, silence at the join, and each pass
    // repeating the first sample for sample.
    let pcm = try await mixedPCM(sources, plan: plan, options: options, on: queue)
    let fadeOutStart = Int(((plan.duration - options.audio.fadeOutSeconds) * 48_000).rounded(.down))
    try #require(pcm.count / 2 >= fadeOutStart)
    func peak(_ frames: Range<Int>) -> Float {
        frames.reduce(Float(0)) { max($0, abs(pcm[$1 * 2]), abs(pcm[$1 * 2 + 1])) }
    }
    for join in 1...2 {
        let frame = loop.startFrame(ofPass: join, rate: 48_000)
        try #require(frame + 1_440 < fadeOutStart)
        let before = peak((frame - 1_440)..<(frame - 960))
        let after = peak((frame + 960)..<(frame + 1_440))
        #expect(before > 0.03 && after > 0.03, "hum around join \(join): \(before), \(after)")
        #expect(peak((frame - 48)..<frame) < 0.2 * before, "no outgoing ramp before join \(join)")
        #expect(peak(frame..<(frame + 48)) < 0.2 * after, "no incoming ramp after join \(join)")
        #expect(abs(pcm[frame * 2]) < 1e-4 && abs(pcm[frame * 2 + 1]) < 1e-4)
        let span = 72_000..<110_000
        if frame + span.upperBound < fadeOutStart {
            let difference = span.reduce(Float(0)) { largest, offset in
                max(largest, abs(pcm[(frame + offset) * 2] - pcm[offset * 2]),
                    abs(pcm[(frame + offset) * 2 + 1] - pcm[offset * 2 + 1]))
            }
            #expect(difference < 1e-4, "pass \(join) differs from the first by \(difference)")
        }
    }

    // Equal endpoints keep the previous behaviour: the loop is the file's own duration, to the bit.
    let even = directory.appending(path: "even.wav")
    try stereoWAV(even, seconds: 4, sample: click)
    let evenDuration = try await AVURLAsset(url: even).load(.duration).seconds
    let evenTrack = try await Unify.analyzeSoundtrack(even)
    #expect(evenTrack.duration.bitPattern == evenDuration.bitPattern)
}

// MARK: Validation

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifySoundtrackValidationRejectsAStreamThatEndsOrFailsAtOnce() async throws {
    let directory = try loopDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let music = directory.appending(path: "tone.wav")
    try stereoWAV(music, seconds: 1) { 0.2 * Float(sin(2 * .pi * 440 * $0)) }
    let queue = MediaReaderQueue("test.unify.validation")
    try await Unify.validateSoundtrack(music, on: queue)

    func message(_ open: @escaping Unify.SoundtrackFirstBlock) async -> String? {
        do {
            try await Unify.validateSoundtrack(music, on: queue, open: open)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    let ended = "The soundtrack tone.wav contains no decoded audio."
    let failed = "Could not decode the audio in the soundtrack tone.wav."
    // The reader opens over the shared loop and then reports the end at once.
    #expect(await message({ _, tracks, loop in
        guard tracks.count == 1, loop.start == .zero, abs(loop.duration.seconds - 1) < 0.001 else {
            throw LuttyError.message("unexpected stream")
        }
        return { nil }
    }) == ended)
    #expect(await message({ _, _, _ in { [] } }) == ended)
    #expect(await message({ _, _, _ in { throw POSIXError(.EIO) } }) == failed)
    #expect(await message({ _, _, _ in throw POSIXError(.EIO) }) == failed)

    // A first-read error while cancellation is pending reports cancellation, not a bad soundtrack.
    let cancelled = Task {
        try await Unify.validateSoundtrack(music, on: queue, open: { _, _, _ in
            {
                withUnsafeCurrentTask { $0?.cancel() }
                throw POSIXError(.EIO)
            }
        })
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
}

// MARK: Clip audio with staggered native-rate tracks and an edited timeline

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifyStaggeredMixedRateClipKeepsEditedGapsAndCutsInActivityAndMix() async throws {
    try await checkStaggeredClip(on: MediaReaderQueue("test.unify.staggered"))
}

private func checkStaggeredClip(on queue: isolated MediaReaderQueue) async throws {
    let directory = try loopDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The first audio track (44.1 kHz, 600 Hz) starts late at 0.7 s and ends early at 2.6 s. The second
    // (32 kHz, 2 kHz) runs for the whole 3 s clip.
    let movie = directory.appending(path: "staggered.mov")
    try await writeFixture(movie, videoSeconds: 3, tracks: [
        FixtureTrack(rate: 44_100, start: 0.7, end: 2.6) { 0.25 * Float(sin(2 * .pi * 600 * $0)) },
        FixtureTrack(rate: 32_000, start: 0, end: 3) { 0.25 * Float(sin(2 * .pi * 2_000 * $0)) },
    ])
    // Ripple-delete 0.3–0.5 s, where only the second track sounds, and 2.0–2.2 s. Leave 1.0–1.4 s as a gap.
    var edits = TimelineEdits()
    for time in [0.3, 0.5, 1.0, 1.4, 2.0, 2.2] {
        let cut = edits.split(at: time, sourceDuration: 3)
        try #require(cut != nil, "split at \(time) s")
    }
    let sections = edits.segments(sourceDuration: 3)
    func section(at source: Double) throws -> UUID {
        try #require(sections.first { abs($0.sourceStart - source) < 1e-6 }).id
    }
    let gapID = try section(at: 1.0)
    let firstCut = try section(at: 0.3)
    let secondCut = try section(at: 2.0)
    edits.rippleDelete = false
    let gapped = edits.delete(segmentID: gapID, sourceDuration: 3)
    edits.rippleDelete = true
    let firstRemoved = edits.delete(segmentID: firstCut, sourceDuration: 3)
    let secondRemoved = edits.delete(segmentID: secondCut, sourceDuration: 3)
    try #require(gapped && firstRemoved && secondRemoved)
    #expect(abs(edits.duration(sourceDuration: 3) - 2.6) < 1e-9)
    var grade = Grade()
    grade.timeline = edits
    let clip = UnifySource(url: movie, grade: grade)

    // Edited time: second track alone to the cut at 0.3 s and on to 0.5 s, both to the gap at 0.8–1.2 s,
    // both across the cut at 1.8 s, then the second alone from 2.2 s.
    let items = try await Unify.analyze([clip])
    let item = try #require(items.first)
    #expect(abs((item.duration ?? 0) - 2.6) < 0.01)
    let activity = try #require(item.activity)
    try #require(activity.binSeconds == 0.05 && activity.levels.count >= 52)
    let single = 0.25 / sqrt(2.0)
    let both = 0.25
    let regions: [(ClosedRange<Double>, Double)] = [
        (0.05...0.25, single), (0.35...0.45, single), (0.55...0.75, both), (0.85...1.15, 0),
        (1.25...1.75, both), (1.85...2.15, both), (2.25...2.55, single),
    ]
    for (range, expected) in regions {
        for bin in Int((range.lowerBound / 0.05).rounded())..<Int((range.upperBound / 0.05).rounded()) {
            let actual = Double(activity.levels[bin])
            if expected == 0 {
                #expect(actual < 0.01, "bin \(bin) in the gap: \(actual)")
            } else {
                #expect(abs(actual - expected) < 0.15 * expected, "bin \(bin): \(actual), expected \(expected)")
            }
        }
    }

    let still = directory.appending(path: "still.png")
    try photo(still, level: 0.5)
    let sources = [UnifySource(url: still), clip, UnifySource(url: still)]
    var options = UnifyOptions(style: .noir)
    options.draft = true
    options.canvas = .square1080
    options.framing = .fill
    options.photoSeconds = 1
    options.transition = .cut
    options.audio.clipAudio = .keep
    options.audio.normalize = false
    options.audio.noiseReduction = 0
    let project = try await Unify.prepare(sources, options: options)
    let segment = try #require(project.plan.segments.first { $0.kind == .clip })
    try #require(segment.playsAudio)
    try #require(abs(segment.sourceStart ?? 1) < 1e-6 && abs((segment.sourceDuration ?? 0) - 2.6) < 0.01)
    let offset = segment.start

    // Decoded stereo in the mixer: the tones are where the edited timeline puts them, on both channels.
    let pcm = try await mixedPCM(sources, plan: project.plan, options: options, on: queue)
    func tones(_ samples: [Float], loud: Double, quiet: Double) {
        for channel in 0..<2 {
            func tone(_ frequency: Double, _ from: Double, _ to: Double) -> Double {
                level(frequency, in: samples, channel: channel, from: offset + from, to: offset + to)
            }
            for (from, to) in [(0.05, 0.25), (0.33, 0.47), (2.25, 2.5)] {
                #expect(tone(2_000, from, to) > loud && tone(600, from, to) < quiet, "channel \(channel) \(from)–\(to) s")
            }
            for (from, to) in [(0.55, 0.75), (1.25, 1.75), (1.85, 2.15)] {
                #expect(tone(2_000, from, to) > loud && tone(600, from, to) > loud, "channel \(channel) \(from)–\(to) s")
            }
            #expect(tone(2_000, 0.85, 1.15) < quiet && tone(600, 0.85, 1.15) < quiet, "channel \(channel) gap")
        }
    }
    tones(pcm, loud: 0.18, quiet: 0.01)
    func peak(_ from: Double, _ to: Double) -> Float {
        let lower = Int(((offset + from) * 48_000).rounded())
        let upper = Int(((offset + to) * 48_000).rounded())
        return (lower..<upper).reduce(Float(0)) { max($0, abs(pcm[$1 * 2]), abs(pcm[$1 * 2 + 1])) }
    }
    // Each track ramps at its own cuts: the first join only the second track crosses, then one both cross.
    for join in [0.3, 1.8] {
        let steady = peak(join - 0.03, join - 0.015)
        #expect(steady > 0.2, "level before the cut at \(join) s: \(steady)")
        #expect(peak(join - 0.0005, join + 0.0005) < 0.3 * steady, "the cut at \(join) s is not ramped")
    }
    #expect(peak(0.82, 1.18) < 0.005, "sound in the edited gap")

    // The exact app and CLI render path, decoded from the finished movie.
    let output = directory.appending(path: "staggered.mp4")
    _ = try await Unify.render(sources: sources, plan: project.plan, options: options, to: output)
    tones(try await decodedStereo(output, on: queue), loud: 0.15, quiet: 0.02)
}
