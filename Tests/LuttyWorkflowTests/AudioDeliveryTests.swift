import AVFoundation
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

// MARK: - Test doubles

/// A voice stage that delays its input by `latencyFrames` and halves it, so its output is
/// distinguishable from the aligned dry path. Counts renders and can fail chosen ones.
private final class CountingVoice: VoiceRendering {
    let channels: Int
    let latencyFrames: Int
    private(set) var renders = 0
    var failingRenders: Set<Int> = []
    private var history: [[Float]]

    init(channels: Int, latency: Int) {
        self.channels = channels
        latencyFrames = latency
        history = Array(repeating: [Float](repeating: 0, count: latency), count: channels)
    }

    func reset() {
        for channel in 0..<channels { history[channel] = [Float](repeating: 0, count: latencyFrames) }
    }

    func render(_ input: UnsafePointer<Float>, into destination: UnsafeMutablePointer<Float>,
                stride: Int, frames: Int) -> Bool {
        renders += 1
        if failingRenders.contains(renders) { return false }
        for channel in 0..<channels {
            for frame in 0..<frames {
                history[channel].append(input[channel * stride + frame])
                destination[channel * stride + frame] = 0.5 * history[channel].removeFirst()
            }
        }
        return true
    }
}

private func stages(_ voice: CountingVoice, rate: Double = 48_000, mode: AudioEdits.VoiceMode) -> AudioProcessorStages {
    AudioProcessorStages(topology: .init(neuralDenoise: false, voiceIsolation: true), sampleRate: rate,
                         channels: voice.channels, voiceMode: mode, makeDenoiser: { _, _ in nil },
                         makeVoice: { _, _ in voice })
}

/// Collects renderer output into one timeline, checking that runs never overlap.
private struct Timeline {
    var samples: [Float] = []
    var runs: [(start: Int64, frames: Int)] = []
    let channels: Int

    mutating func add(_ chunk: UnsafeBufferPointer<Float>, at start: Int64) {
        let frames = chunk.count / channels
        if let last = runs.last, last.start + Int64(last.frames) == start {
            runs[runs.count - 1].frames += frames
        } else {
            runs.append((start, frames))
        }
        let needed = Int(start) * channels
        if samples.count < needed { samples.append(contentsOf: repeatElement(0, count: needed - samples.count)) }
        precondition(samples.count == needed, "renderer output overlapped")
        samples.append(contentsOf: chunk)
    }
}

private func renderer() throws -> AudioExportRenderer {
    let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: 1, outputChannels: 1,
                                       ceilingDB: -1, sourceLayout: nil, aac: nil)
    return try AudioExportRenderer(edits: gainEdits(-1), gain: 1, delivery: delivery, channelLabels: nil, engines: .basic)
}

private func gainEdits(_ decibels: Double) -> AudioEdits {
    var edits = AudioEdits()
    edits.gainDB = decibels
    return edits
}

// MARK: - Export renderer

@Test(.fastTest, .timeLimit(.minutes(1))) func rendererKeepsSparseTimestampsGapsAndOverlaps() throws {
    let gain = Float(pow(10, -1.0 / 20))
    func clicks(_ count: Int) -> [Float] {
        var block = [Float](repeating: 0, count: count)
        block[0] = 0.5
        block[count - 1] = -0.5
        return block
    }
    // Two 128-frame runs at frames 20 and 400: the hole becomes silence, every click keeps its frame.
    let chain = try renderer()
    var timeline = Timeline(channels: 1)
    try chain.render(try makePCMSampleBuffer(clicks(128), at: 20)) { timeline.add($0, at: $1) }
    try chain.render(try makePCMSampleBuffer(clicks(128), at: 400)) { timeline.add($0, at: $1) }
    try chain.finish { timeline.add($0, at: $1) }
    try chain.finish { timeline.add($0, at: $1) }
    #expect(timeline.runs.count == 1 && timeline.runs[0].start == 20)
    #expect(timeline.samples.count == 528, "rendered through frame \(timeline.samples.count)")
    let loud = timeline.samples.indices.filter { abs(timeline.samples[$0]) > 0.1 }
    #expect(loud == [20, 147, 400, 527], "clicks at \(loud)")
    #expect(abs(timeline.samples[20] - 0.5 * gain) < 1e-4)
    #expect(timeline.samples[148..<400].allSatisfy { $0 == 0 })

    // A run shorter than the latency, a hole longer than a second, and an overlap of one frame.
    let delayed = try renderer()
    #expect(delayed.latencyFrames > 64)
    var split = Timeline(channels: 1)
    try delayed.render(try makePCMSampleBuffer(clicks(64), at: 20)) { split.add($0, at: $1) }
    let later: Int64 = 20 + 2 * 48_000
    try delayed.render(try makePCMSampleBuffer(clicks(64), at: later)) { split.add($0, at: $1) }
    // One frame earlier than expected: the overlapping first frame is dropped.
    try delayed.render(try makePCMSampleBuffer(clicks(64), at: later + 63)) { split.add($0, at: $1) }
    try delayed.finish { split.add($0, at: $1) }
    #expect(split.runs.map(\.start) == [20, later], "runs \(split.runs)")
    // Latency compensation keeps each run exactly as long as its input.
    #expect(split.runs.map(\.frames) == [64, 127])
    let marks = split.samples.indices.filter { abs(split.samples[$0]) > 0.1 }
    #expect(marks == [20, 83, Int(later), Int(later) + 63, Int(later) + 126], "marks at \(marks)")
}

// MARK: - Preview tap

/// Planar stereo source frames served the way a player serves a pre-effects tap: one slice per
/// callback, each pull starting at the slice with its exact timeline range, silence with valid
/// ranges after the end, and a zero-length silent slice at the target while a seek completes.
private final class FakeTapSource {
    let left: [Float]
    let right: [Float]
    var sliceStart = 0
    var startOfStream = true
    /// Set by `seek`: the next callback announces the target with a zero-length slice.
    var announcing = false
    /// The largest request any pull made.
    private(set) var largestRequest = 0

    init(frames: Int) {
        var noise = TestNoise(seed: 11)
        left = (0..<frames).map { _ in Float(0.05 * noise.next()) }
        right = (0..<frames).map { _ in Float(0.03 * noise.next()) }
    }

    func seek(to frame: Int) {
        sliceStart = frame
        announcing = true
    }

    func pull(_ count: Int, _ list: UnsafeMutableAudioBufferListPointer) -> AudioTapPull {
        largestRequest = max(largestRequest, count)
        for (index, lane) in [left, right].enumerated() {
            let data = list[index].mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<count {
                let position = sliceStart + frame
                data[frame] = !announcing && position < lane.count ? lane[position] : 0
            }
        }
        let flags: MTAudioProcessingTapFlags = startOfStream ? MTAudioProcessingTapFlags(kMTAudioProcessingTapFlag_StartOfStream) : 0
        let duration = announcing ? 0 : count
        return AudioTapPull(status: noErr, frames: count, flags: flags,
                            timeRange: CMTimeRange(start: CMTime(value: CMTimeValue(sliceStart), timescale: 48_000),
                                                   duration: CMTime(value: CMTimeValue(duration), timescale: 48_000)))
    }

    /// The same frames as a renderer feed: interleaved buffers of 1,000 frames from any frame.
    var feed: AudioPreviewFeed { ArrayFeed(left: left, right: right) }
}

private final class ArrayFeed: AudioPreviewFeed {
    let left: [Float]
    let right: [Float]
    init(left: [Float], right: [Float]) {
        self.left = left
        self.right = right
    }

    func start(at frame: Int64) throws -> AudioPreviewFeedReader { Reader(feed: self, position: Int(frame)) }

    final class Reader: AudioPreviewFeedReader {
        let feed: ArrayFeed
        var position: Int
        init(feed: ArrayFeed, position: Int) {
            self.feed = feed
            self.position = position
        }

        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
            let count = min(1_000, feed.left.count - position)
            guard count > 0 else { return false }
            let samples = (0..<count).flatMap { [feed.left[position + $0], feed.right[position + $0]] }
            try samples.withUnsafeBufferPointer { try body($0, Int64(position)) }
            position += count
            return true
        }

        func cancel() {}
    }
}

private let planarStereo = AudioStreamBasicDescription(
    mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
    mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)

/// Plays `slices` callbacks of `client` and returns what each delivered, keyed by timeline frame.
private func play(_ client: AudioPlayerTap, _ source: FakeTapSource, slice: Int = 512,
                  slices: Int) -> [Int: (left: Float, right: Float)] {
    var played: [Int: (left: Float, right: Float)] = [:]
    let storage = UnsafeMutablePointer<Float>.allocate(capacity: 2 * slice)
    defer { storage.deallocate() }
    let list = AudioBufferList.allocate(maximumBuffers: 2)
    defer { free(list.unsafeMutablePointer) }
    var flags: MTAudioProcessingTapFlags = 0
    for _ in 0..<slices {
        for channel in 0..<2 {
            list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(slice * 4),
                                        mData: UnsafeMutableRawPointer(storage + channel * slice))
        }
        let announcing = source.announcing
        let produced = client.process(frames: slice, output: list, flags: &flags, pull: source.pull)
        source.startOfStream = false
        source.announcing = false
        guard !announcing else { continue }
        let left = list[0].mData!.assumingMemoryBound(to: Float.self)
        let right = list[1].mData!.assumingMemoryBound(to: Float.self)
        for frame in 0..<produced { played[source.sliceStart + frame] = (left[frame], right[frame]) }
        source.sliceStart += slice
    }
    return played
}

/// The same chain run offline over the source from `start`, its latency dropped and its tail drained.
private func reference(_ source: FakeTapSource, from start: Int, edits: AudioEdits, voiceLatency: Int) -> (left: [Float], right: [Float]) {
    let voice = CountingVoice(channels: 2, latency: voiceLatency)
    var processor = AudioProcessor(edits: edits, rate: 48_000, channels: 2, stages: stages(voice, mode: edits.voiceMode))
    let frames = source.left.count - start
    let latency = processor.latencyFrames
    var interleaved = (0..<(frames + latency)).flatMap { frame -> [Float] in
        frame < frames ? [source.left[start + frame], source.right[start + frame]] : [0, 0]
    }
    interleaved.withUnsafeMutableBytes { raw in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
            mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
        withUnsafeMutablePointer(to: &list) { processor.process(UnsafeMutableAudioBufferListPointer($0), frames: frames + latency) }
    }
    let aligned = Array(interleaved[(2 * latency)...])
    return ((0..<frames).map { aligned[2 * $0] }, (0..<frames).map { aligned[2 * $0 + 1] })
}

@Test(.fastTest, .timeLimit(.minutes(1))) func previewTapPlaysEveryProcessedFrameAtItsTimelinePosition() {
    var edits = AudioEdits()
    edits.voiceMode = .isolate
    edits.gainDB = -2
    let frames = 6_000
    let source = FakeTapSource(frames: frames)
    let voice = CountingVoice(channels: 2, latency: 300)
    let client = AudioPlayerTap.makeClient(edits: edits, gain: 1, boundaries: .empty, channelLabels: nil, channels: 2,
                                           meterOutput: true, stages: stages(voice, mode: .isolate),
                                           previewSource: AudioPreviewSource(layout: nil, layoutChannels: nil) { _, _ in source.feed },
                                           waitsForRenderer: true)
    client.rendererWaitLimit = 5
    client.prepare(maxFrames: 512, format: planarStereo)
    defer { client.unprepare() }
    #expect(client.latencySeconds > 300 / 48_000)

    func expectMatches(_ played: [Int: (left: Float, right: Float)], from start: Int, through end: Int) {
        let expected = reference(source, from: start, edits: edits, voiceLatency: 300)
        var worst: Float = 0
        var missing = 0
        for frame in start..<end {
            guard let sample = played[frame] else { missing += 1; continue }
            worst = max(worst, abs(sample.left - expected.left[frame - start]), abs(sample.right - expected.right[frame - start]))
        }
        #expect(missing == 0 && worst < 1e-6, "frames \(start)..<\(end): \(missing) missing, worst error \(worst)")
    }

    // From the start through the end in one run: the first and last frames play processed in place,
    // the drained tail included, and the slices after the end are silent.
    let whole = play(client, source, slices: 14)
    expectMatches(whole, from: 0, through: frames)
    #expect((frames..<(14 * 512)).allSatisfy { whole[$0].map { $0.left == 0 && $0.right == 0 } ?? false })
    #expect(source.largestRequest == 512, "a pull asked for \(source.largestRequest) frames")
    #expect(client.restarts == 1)
    // Seek twice: the player announces each target with an empty slice, and playback resumes there in place.
    for (index, start) in [3_333, 1_000].enumerated() {
        source.seek(to: start)
        let after = play(client, source, slices: 4)
        expectMatches(after, from: start, through: start + 3 * 512)
        #expect(client.restarts == 2 + index)
    }
    #expect(client.issue == nil)
    #expect(client.pollMeter() != nil)
    #expect(client.previewStats?.missingFrames == 0)
}

/// A busy Mac can take longer to render a clip than the clip lasts.
@Test(.fastTest, .timeLimit(.minutes(1))) func previewTapCopesWithALateRenderer() {
    /// Delivers `feed` one buffer at a time after a pause, or nothing at all without one.
    final class Late: AudioPreviewFeed {
        let feed: AudioPreviewFeed?
        let pause: UInt32
        init(_ feed: AudioPreviewFeed?, pause: UInt32) {
            self.feed = feed
            self.pause = pause
        }
        func start(at frame: Int64) throws -> AudioPreviewFeedReader { Reader(try feed?.start(at: frame), pause: pause) }

        final class Reader: AudioPreviewFeedReader {
            let reader: AudioPreviewFeedReader?
            let pause: UInt32
            init(_ reader: AudioPreviewFeedReader?, pause: UInt32) {
                self.reader = reader
                self.pause = pause
            }
            func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
                usleep(pause)
                return try reader?.next(body) ?? true
            }
            func cancel() { reader?.cancel() }
        }
    }
    func client(_ feed: AudioPreviewFeed, waits: Bool, stallLimit: Double = 10) -> AudioPlayerTap {
        let client = AudioPlayerTap.makeClient(edits: gainEdits(-6), gain: 1, boundaries: .empty, channelLabels: nil,
                                               channels: 2, meterOutput: true, stages: nil,
                                               previewSource: AudioPreviewSource(layout: nil, layoutChannels: nil) { _, _ in feed },
                                               waitsForRenderer: waits)
        client.rendererStallLimit = stallLimit
        client.prepare(maxFrames: 512, format: planarStereo)
        return client
    }

    // A player can't wait, so it plays the source itself with the gain applied.
    let source = FakeTapSource(frames: 4_000)
    let live = client(Late(nil, pause: 5_000), waits: false)
    defer { live.unprepare() }
    let played = play(live, source, slices: 4)
    let gain = Float(pow(10, -6.0 / 20))
    #expect((0..<2_048).allSatisfy { abs((played[$0]?.left ?? 1) - source.left[$0] * gain) < 1e-6 })
    #expect(live.previewStats?.missingFrames == 2_048)

    // A reader waits as long as buffers keep coming: 32 of them pass the limit together, but not one by one.
    let long = FakeTapSource(frames: 32_000)
    let slow = client(Late(long.feed, pause: 20_000), waits: true, stallLimit: 0.5)
    defer { slow.unprepare() }
    _ = play(slow, long, slices: 62)
    #expect(slow.previewStats?.missingFrames == 0)
    #expect(slow.issue == nil)

    // When nothing comes it gives up and says so.
    let stalled = client(Late(nil, pause: 5_000), waits: true, stallLimit: 0.05)
    defer { stalled.unprepare() }
    _ = play(stalled, FakeTapSource(frames: 4_000), slices: 4)
    #expect(stalled.previewStats?.missingFrames == 2_048)
    #expect(stalled.issue != nil)
}

// MARK: - Voice and denoise stages

@Test(.fastTest, .timeLimit(.minutes(1))) func voiceStopsRenderingWhenOffAndFallsBackToAlignedDry() {
    let voice = CountingVoice(channels: 2, latency: 64)
    var edits = AudioEdits()
    edits.voiceMode = .isolate
    var processor = AudioProcessor(edits: edits, rate: 48_000, channels: 2, applyLimiter: false,
                                   stages: stages(voice, mode: .isolate))
    var noise = TestNoise(seed: 5)
    var input: [Float] = []
    var output: [Float] = []
    func run(blocks: Int) {
        for _ in 0..<blocks {
            var block = (0..<512).flatMap { _ in [Float(0.2 + 0.05 * noise.next()), Float(-0.3 + 0.05 * noise.next())] }
            input += block
            block.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
                    mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                withUnsafeMutablePointer(to: &list) { processor.process(UnsafeMutableAudioBufferListPointer($0), frames: 512) }
            }
            output += block
        }
    }
    func dry(_ frame: Int, _ channel: Int) -> Float { frame >= 64 ? input[2 * (frame - 64) + channel] : 0 }

    run(blocks: 4)
    #expect(voice.renders == 4)
    // Isolate plays the unit's half-level voice, aligned with the dry delay, per channel.
    for frame in [600, 1_500] {
        #expect(abs(output[2 * frame] - 0.5 * dry(frame, 0)) < 1e-5)
        #expect(abs(output[2 * frame + 1] - 0.5 * dry(frame, 1)) < 1e-5)
    }

    // A failed render plays the aligned dry signal for that block, in both channels.
    voice.failingRenders = [5]
    run(blocks: 1)
    let failed = 4 * 512
    #expect((failed..<(failed + 512)).allSatisfy { abs(output[2 * $0] - dry($0, 0)) < 1e-6 && abs(output[2 * $0 + 1] - dry($0, 1)) < 1e-6 })
    #expect(processor.voiceFailures == 1)
    // The unit restarts, warms up for its latency on the dry path, then ramps back without steps.
    run(blocks: 40)
    let recovered = output[(2 * (failed + 512))...]
    let steps = stride(from: 2, to: recovered.count, by: 2).map { index in
        abs(recovered[recovered.startIndex + index] - recovered[recovered.startIndex + index - 2])
    }
    #expect((steps.max() ?? 1) < 0.15, "recovery stepped by \(steps.max() ?? 1)")
    #expect(abs(output[output.count - 2] - 0.5 * dry(output.count / 2 - 1, 0)) < 1e-4)

    // Voice Off ramps to dry, then stops inference within a bounded number of blocks.
    edits.voiceMode = .off
    processor.update(edits: edits)
    run(blocks: 40)
    #expect(!processor.isVoiceRendering)
    let rendersWhenIdle = voice.renders
    run(blocks: 20)
    #expect(voice.renders == rendersWhenIdle)
    let end = output.count / 2 - 1
    #expect(abs(output[2 * end] - dry(end, 0)) < 1e-6 && abs(output[2 * end + 1] - dry(end, 1)) < 1e-6)

    // Isolate again: the unit restarts and the output follows it once warmed up and ramped.
    edits.voiceMode = .isolate
    processor.update(edits: edits)
    run(blocks: 40)
    #expect(voice.renders == rendersWhenIdle + 40)
    let last = output.count / 2 - 1
    #expect(abs(output[2 * last] - 0.5 * dry(last, 0)) < 1e-4)
}

// MARK: - Crossfades

/// Applies a boundary plan slice by slice, as successive render callbacks do.
private func applying(_ plan: AudioEditing.BoundaryPlan, to original: [Float], from start: Int = 0, slices: [Int],
                      rate: Double = 48_000) -> [Float] {
    var samples = original
    var offset = 0
    for count in slices {
        samples.withUnsafeMutableBufferPointer { buffer in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(count * 4),
                mData: UnsafeMutableRawPointer(buffer.baseAddress! + offset)))
            withUnsafeMutablePointer(to: &list) {
                AudioEditing.applyBoundaries(plan, levels: ShotLevelGain(plan.levels, rate: rate), to: UnsafeMutableAudioBufferListPointer($0), frames: count,
                                             start: CMTime(value: CMTimeValue(start + offset), timescale: CMTimeScale(rate)), rate: rate)
            }
        }
        offset += count
    }
    return samples
}

private func outgoing(_ frame: Int) -> Float { Float(0.3 * sin(Double(frame) * 0.01)) }
private func incoming(_ frame: Int) -> Float { Float(0.3 * cos(Double(frame) * 0.013)) }

/// What an equal-power crossfade plays at `frame` when it is centred on `centre`.
private func crossfaded(_ frame: Int, centre: Int, half: Int) -> Float {
    if frame < centre - half { return outgoing(frame) }
    if frame >= centre + half { return incoming(frame) }
    let progress = (Double(frame - (centre - half)) + 0.5) / Double(2 * half)
    return Float(cos(progress * .pi / 2)) * outgoing(frame) + Float(sin(progress * .pi / 2)) * incoming(frame)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func crossfadesUseWholeFramesInEverySlice() {
    // A join at a fractional 29.97 fps frame time: 37 × 1001/30000 s = 59 259.2 frames.
    let half = 240
    let joinFrame = 59_259
    var plan = AudioEditing.BoundaryPlan()
    plan.sampleRate = 48_000
    plan.channels = 1
    // Many distant joins before the real one exercise the ordered search.
    plan.crossfades = (0..<1_000).map { index in
        AudioEditing.BoundaryCrossfade(join: CMTime(value: CMTimeValue(index * 50), timescale: 48_000), halfFrames: 10,
                                       incoming: [Float](repeating: 0, count: 10), outgoing: [Float](repeating: 0, count: 10))
    } + [AudioEditing.BoundaryCrossfade(join: CMTime(value: 37 * 1_001, timescale: 30_000), halfFrames: half,
                                         incoming: ((joinFrame - half)..<joinFrame).map(incoming),
                                         outgoing: (joinFrame..<(joinFrame + half)).map(outgoing))]
    let start = joinFrame - 600
    let original = (start..<(joinFrame + 600)).map { $0 < joinFrame ? outgoing($0) : incoming($0) }
    let whole = applying(plan, to: original, from: start, slices: [1_200])
    #expect(applying(plan, to: original, from: start, slices: [Int](repeating: 1, count: 1_200)) == whole)
    // The overlap is centred on the rounded join frame. Outside it nothing is touched.
    #expect(whole.indices.allSatisfy { abs(whole[$0] - crossfaded(start + $0, centre: joinFrame, half: half)) < 1e-5 })
    #expect(whole[joinFrame - half - 1 - start] == outgoing(joinFrame - half - 1))
    #expect(whole[joinFrame + half - start] == incoming(joinFrame + half))

    // Sound can change before the picture does or after it. Until then the first shot is heard, and from then on the second.
    for (offset, slices) in [(0, [2_777, 3_223]), (-1_000, [2_100, 3_900]), (1_000, [3_900, 2_100])] {
        let (join, half) = (3_000, 200)
        var plan = AudioEditing.BoundaryPlan()
        plan.sampleRate = 48_000
        plan.channels = 1
        plan.crossfades = [AudioEditing.BoundaryCrossfade(
            join: CMTime(value: CMTimeValue(join), timescale: 48_000), halfFrames: half, offsetFrames: offset,
            incoming: ((join - max(0, half - offset))..<join).map(incoming),
            outgoing: (join..<(join + max(0, half + offset))).map(outgoing))]
        plan.fallbackFades = [.init(timeRange: CMTimeRange(start: CMTime(value: CMTimeValue(join - 384), timescale: 48_000),
                                                           duration: CMTime(value: 384, timescale: 48_000)), isFadeIn: false)]
        let mixed = applying(plan, to: (0..<6_000).map { $0 < join ? outgoing($0) : incoming($0) }, slices: slices)
        #expect(mixed.indices.allSatisfy { abs(mixed[$0] - crossfaded($0, centre: join + offset, half: half)) < 1e-5 },
                "sound moved by \(offset) frames")

        // At another rate the sound kept for the overlap doesn't fit, so the join dips to silence instead.
        let flat = applying(plan, to: [Float](repeating: 0.5, count: 3_000), slices: [3_000], rate: 44_100)
        let dip = Int((Double(join) / 48_000 * 44_100).rounded()) - 1
        #expect(flat[0] == 0.5 && abs(flat[dip]) < 0.01)
    }

    // The transition sets how long the overlap is and how far the sound moves. A plain cut gets a short overlap.
    let second = UUID()
    let transition = ResolvedTransitionSpan(
        incomingSectionID: second, outgoingSectionID: UUID(),
        transition: TimelineTransition(incomingSectionID: second, kind: .dissolve, duration: 0.5,
                                       audioCrossfadeDuration: 1.6, audioSplitOffset: -0.75),
        joinEditedTime: 4, effectiveDuration: 0.5, effectiveAudioCrossfade: 1.6, effectiveAudioSplitOffset: -0.75,
        wasClampedByHandles: false)
    for (span, half, split) in [(transition, 0.8, -0.75), (nil, AudioEditing.crossfadeHalfSeconds, 0)] {
        let join = AudioEditing.resolvedAudioJoinParameters(for: span, outgoingDuration: 4, incomingDuration: 4)
        #expect(abs(join.halfSeconds - half) < 1e-6 && abs(join.splitOffsetSeconds - split) < 1e-6)
    }
}

// MARK: - Export stream cancellation

private final class FakeAudioSource: AudioSampleSource {
    var buffers: [CMSampleBuffer]
    let blockAt: Int?
    let gate = DispatchSemaphore(value: 0)
    let entered = DispatchSemaphore(value: 0)
    private(set) var reads = 0
    private(set) var cancelled = false
    var completed: Bool { !cancelled && buffers.isEmpty }
    var error: Error? { nil }

    init(buffers: [CMSampleBuffer], blockAt: Int? = nil) {
        self.buffers = buffers
        self.blockAt = blockAt
    }

    func start() throws {}

    func next() -> CMSampleBuffer? {
        reads += 1
        if reads == blockAt {
            entered.signal()
            gate.wait()
        }
        guard !cancelled, !buffers.isEmpty else { return nil }
        return buffers.removeFirst()
    }

    func cancel() { cancelled = true }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func exportStreamStopsOnCancelAndFlushesOnlyAfterACleanEnd() throws {
    let tone = (0..<256).map { Float(0.1 * sin(Double($0) * 0.2)) }
    func buffers(_ count: Int) throws -> [CMSampleBuffer] {
        try (0..<count).map { try makePCMSampleBuffer(tone, at: Int64($0 * 256)) }
    }

    // Cancelled while a read is blocked: the read finishes, nothing else is produced, the tail is
    // not flushed, and the source and chain are released on the reading thread.
    weak var weakSource: FakeAudioSource?
    weak var weakRenderer: AudioExportRenderer?
    var stream: ProcessedAudioStream?
    do {
        let source = FakeAudioSource(buffers: try buffers(8), blockAt: 3)
        let chain = try renderer()
        weakSource = source
        weakRenderer = chain
        stream = ProcessedAudioStream(source: source, renderer: chain)
    }
    let produced = OSAllocatedUnfairLock(initialState: 0)
    let finished = DispatchSemaphore(value: 0)
    let reader = stream!
    DispatchQueue.global().async {
        while let sample = try? reader.next() { produced.withLock { $0 += sample.numSamples } }
        finished.signal()
    }
    #expect(weakSource?.entered.wait(timeout: .now() + 10) == .success)
    reader.cancel()
    weakSource?.gate.signal()
    #expect(finished.wait(timeout: .now() + 10) == .success)
    // Two buffers were read before the block; the chain's latency held back part of them.
    #expect(produced.withLock { $0 } < 2 * 256)
    #expect(try reader.next() == nil)
    stream = nil
    #expect(weakSource == nil && weakRenderer == nil)

    // Cancelled while the chain is still absorbing its latency at startup.
    let startup = ProcessedAudioStream(source: FakeAudioSource(buffers: try buffers(1)), renderer: try renderer())
    startup.cancel()
    #expect(try startup.next() == nil)

    // A clean end flushes the tail: a buffer shorter than the latency still comes out whole.
    let short = ProcessedAudioStream(source: FakeAudioSource(buffers: [try makePCMSampleBuffer(Array(tone.prefix(10)), at: 0)]),
                                     renderer: try renderer())
    var frames = 0
    while let sample = try short.next() { frames += sample.numSamples }
    #expect(frames == 10)
    // A clean end with no audio produces nothing and no error.
    let empty = ProcessedAudioStream(source: FakeAudioSource(buffers: []), renderer: try renderer())
    #expect(try empty.next() == nil)
}
