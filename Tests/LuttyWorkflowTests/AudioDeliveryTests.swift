import AVFoundation
import Foundation
import os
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

/// Interleaved Float32 sample buffers with explicit timestamps.
private func sampleBuffer(_ samples: [Float], channels: Int, at frame: Int64, rate: Double = 48_000) throws -> CMSampleBuffer {
    var stream = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    var description: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
    var block: CMBlockBuffer?
    let bytes = samples.count * 4
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                       customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                       flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!,
                                                                 offsetIntoDestination: 0, dataLength: bytes) }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block!, formatDescription: description!, sampleCount: samples.count / channels,
        presentationTimeStamp: CMTime(value: frame, timescale: CMTimeScale(rate)), packetDescriptions: nil,
        sampleBufferOut: &sample)
    return try #require(sample)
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

private func renderer(channels: Int = 1, output: Int? = nil,
                      layout: Data? = nil) throws -> AudioExportRenderer {
    var edits = AudioEdits()
    edits.gainDB = -1
    let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: channels, outputChannels: output ?? channels,
                                       ceilingDB: -1, sourceLayout: layout, aac: nil)
    return try AudioExportRenderer(edits: edits, gain: 1, delivery: delivery, channelLabels: nil, engines: .basic)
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
    try chain.render(try sampleBuffer(clicks(128), channels: 1, at: 20)) { timeline.add($0, at: $1) }
    try chain.render(try sampleBuffer(clicks(128), channels: 1, at: 400)) { timeline.add($0, at: $1) }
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
    try delayed.render(try sampleBuffer(clicks(64), channels: 1, at: 20)) { split.add($0, at: $1) }
    let later: Int64 = 20 + 2 * 48_000
    try delayed.render(try sampleBuffer(clicks(64), channels: 1, at: later)) { split.add($0, at: $1) }
    // One frame earlier than expected: the overlapping first frame is dropped.
    try delayed.render(try sampleBuffer(clicks(64), channels: 1, at: later + 63)) { split.add($0, at: $1) }
    try delayed.finish { split.add($0, at: $1) }
    #expect(split.runs.map(\.start) == [20, later], "runs \(split.runs)")
    // Latency compensation keeps each run exactly as long as its input.
    #expect(split.runs.map(\.frames) == [64, 127])
    let marks = split.samples.indices.filter { abs(split.samples[$0]) > 0.1 }
    #expect(marks == [20, 83, Int(later), Int(later) + 63, Int(later) + 126], "marks at \(marks)")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func rendererMapsChannelsAfterTheLimiter() throws {
    // Correlated stereo folds to mono at the same amplitude.
    let stereo = try renderer(channels: 2, output: 1)
    var mono = Timeline(channels: 1)
    let tone = (0..<480).flatMap { frame -> [Float] in
        let value = Float(0.25 * sin(2 * .pi * 997 * Double(frame) / 48_000))
        return [value, value]
    }
    try stereo.render(try sampleBuffer(tone, channels: 2, at: 0)) { mono.add($0, at: $1) }
    try stereo.finish { mono.add($0, at: $1) }
    #expect(mono.samples.count == 480)
    let gain = Float(pow(10, -1.0 / 20))
    for frame in [7, 100, 479] { #expect(abs(mono.samples[frame] - tone[2 * frame] * gain) < 1e-5) }
    #expect(stereo.outputWeights == [1])

    // Mono upmixes to both channels at unity.
    let upmix = try renderer(channels: 1, output: 2)
    var both = Timeline(channels: 2)
    try upmix.render(try sampleBuffer((0..<480).map { tone[2 * $0] }, channels: 1, at: 0)) { both.add($0, at: $1) }
    try upmix.finish { both.add($0, at: $1) }
    #expect(both.samples.count == 960)
    #expect((0..<480).allSatisfy { both.samples[2 * $0] == both.samples[2 * $0 + 1] })

    // A 5.1 centre-only signal reaches both stereo channels equally, below the source level.
    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
    let surround = try renderer(channels: 6, output: 2, layout: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size))
    var folded = Timeline(channels: 2)
    let centre = (0..<480).flatMap { frame -> [Float] in [0, 0, tone[2 * frame], 0, 0, 0] }
    try surround.render(try sampleBuffer(centre, channels: 6, at: 0)) { folded.add($0, at: $1) }
    try surround.finish { folded.add($0, at: $1) }
    let left = (0..<480).map { folded.samples[2 * $0] }
    let right = (0..<480).map { folded.samples[2 * $0 + 1] }
    #expect(left == right)
    let ratio = (left.map(abs).max() ?? 0) / ((0..<480).map { abs(tone[2 * $0]) }.max()! * gain)
    // BS.775 sends the centre at −3 dB, then the matrix is normalised for headroom.
    #expect(ratio > 0.25 && ratio < 0.72, "centre folded at \(ratio)")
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

@Test(.fastTest, .timeLimit(.minutes(1))) func previewTapPlaysItsSourceWhileTheRendererIsNotReady() {
    var edits = AudioEdits()
    edits.gainDB = -6
    let source = FakeTapSource(frames: 4_000)
    // A feed that never delivers: every frame plays from the tap's source with the gain applied.
    final class Stalled: AudioPreviewFeed, AudioPreviewFeedReader {
        func start(at frame: Int64) throws -> AudioPreviewFeedReader { self }
        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool { usleep(20_000); return true }
        func cancel() {}
    }
    let client = AudioPlayerTap.makeClient(edits: edits, gain: 1, boundaries: .empty, channelLabels: nil, channels: 2,
                                           meterOutput: true, stages: nil,
                                           previewSource: AudioPreviewSource(layout: nil, layoutChannels: nil) { _, _ in Stalled() })
    client.prepare(maxFrames: 512, format: planarStereo)
    defer { client.unprepare() }
    let played = play(client, source, slices: 4)
    let gain = Float(pow(10, -6.0 / 20))
    let worst = (0..<2_048).map { abs(played[$0]!.left - source.left[$0] * gain) }.max() ?? 1
    #expect(worst < 1e-6)
    #expect(client.previewStats?.missingFrames == 2_048)
}

/// A busy Mac can take longer to render a clip than the clip lasts. A reader must still get every processed frame.
@Test(.fastTest, .timeLimit(.minutes(1))) func readerTapWaitsForASlowRendererAndReportsAStalledOne() {
    final class Slow: AudioPreviewFeed {
        let feed: AudioPreviewFeed
        init(_ feed: AudioPreviewFeed) { self.feed = feed }
        func start(at frame: Int64) throws -> AudioPreviewFeedReader { Reader(try feed.start(at: frame)) }

        final class Reader: AudioPreviewFeedReader {
            let reader: AudioPreviewFeedReader
            init(_ reader: AudioPreviewFeedReader) { self.reader = reader }
            func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
                usleep(50_000)
                return try reader.next(body)
            }
            func cancel() { reader.cancel() }
        }
    }
    final class Stalled: AudioPreviewFeed, AudioPreviewFeedReader {
        func start(at frame: Int64) throws -> AudioPreviewFeedReader { self }
        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool { usleep(5_000); return true }
        func cancel() {}
    }
    func client(_ feed: AudioPreviewFeed, stallLimit: Double) -> AudioPlayerTap {
        let client = AudioPlayerTap.makeClient(edits: gainEdits(-6), gain: 1, boundaries: .empty, channelLabels: nil,
                                               channels: 2, meterOutput: false, stages: nil,
                                               previewSource: AudioPreviewSource(layout: nil, layoutChannels: nil) { _, _ in feed },
                                               waitsForRenderer: true)
        client.rendererStallLimit = stallLimit
        client.prepare(maxFrames: 512, format: planarStereo)
        return client
    }

    // 32 buffers, 50 ms each: well past the limit in total, never past it between buffers.
    let source = FakeTapSource(frames: 32_000)
    let slow = client(Slow(source.feed), stallLimit: 1)
    defer { slow.unprepare() }
    _ = play(slow, source, slices: 62)
    #expect(slow.previewStats?.missingFrames == 0)
    #expect(slow.issue == nil)

    let stalled = client(Stalled(), stallLimit: 0.05)
    defer { stalled.unprepare() }
    _ = play(stalled, FakeTapSource(frames: 4_000), slices: 4)
    #expect(stalled.previewStats?.missingFrames == 2_048)
    #expect(stalled.issue != nil)
}

private func gainEdits(_ decibels: Double) -> AudioEdits {
    var edits = AudioEdits()
    edits.gainDB = decibels
    return edits
}

@Test(.fastTest, .timeLimit(.minutes(1))) func tapReportsOnlyFramesEveryLaneHolds() {
    let client = AudioPlayerTap.makeClient(edits: gainEdits(-3), gain: 1, boundaries: .empty, channelLabels: nil,
                                           channels: 2, meterOutput: false, stages: nil)
    client.prepare(maxFrames: 512, format: planarStereo)
    defer { client.unprepare() }
    // The left lane has no memory; the right holds four frames followed by guard values.
    let right = UnsafeMutablePointer<Float>.allocate(capacity: 8)
    defer { right.deallocate() }
    right.initialize(repeating: 99, count: 8)
    let list = AudioBufferList.allocate(maximumBuffers: 2)
    defer { free(list.unsafeMutablePointer) }
    list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
    list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 16, mData: UnsafeMutableRawPointer(right))
    var flags: MTAudioProcessingTapFlags = 0
    let produced = client.process(frames: 8, output: list, flags: &flags) { count, buffers in
        for lane in 0..<2 {
            let data = buffers[lane].mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<count { data[frame] = 0.5 }
        }
        return AudioTapPull(status: noErr, frames: count, flags: 0,
                            timeRange: CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue(count), timescale: 48_000)))
    }
    #expect(produced == 4)
    #expect(list[0].mData != nil && list[0].mDataByteSize == 16 && list[1].mDataByteSize == 16)
    #expect((4..<8).allSatisfy { right[$0] == 99 })
    #expect((0..<4).allSatisfy { right[$0] != 99 })
}

@Test(.fastTest, .timeLimit(.minutes(1))) func tapReportsAPullThePlayerRefuses() {
    let client = AudioPlayerTap.makeClient(edits: gainEdits(-3), gain: 1, boundaries: .empty, channelLabels: nil,
                                           channels: 2, meterOutput: true, stages: nil)
    client.prepare(maxFrames: 512, format: planarStereo)
    defer { client.unprepare() }
    let storage = UnsafeMutablePointer<Float>.allocate(capacity: 1_024)
    defer { storage.deallocate() }
    let list = AudioBufferList.allocate(maximumBuffers: 2)
    defer { free(list.unsafeMutablePointer) }
    for lane in 0..<2 {
        list[lane] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 2_048, mData: UnsafeMutableRawPointer(storage + lane * 512))
    }
    var flags: MTAudioProcessingTapFlags = 0
    var requested: [Int] = []
    let produced = client.process(frames: 512, output: list, flags: &flags) { count, _ in
        requested.append(count)
        return AudioTapPull(status: kAudioUnitErr_TooManyFramesToProcess, frames: 0, flags: 0, timeRange: .invalid)
    }
    #expect(produced == 0)
    #expect(requested == [512])
    #expect(client.issue?.contains("no audio") == true)
}

/// An Audio Unit that rejects the stream format is absent from the chain: no latency, the filter
/// path shapes the voice, and the panel names the filter.
@Test(.fastTest, .timeLimit(.minutes(1))) func voiceStageFallsBackWhenTheUnitRejectsTheFormat() {
    var edits = AudioEdits()
    edits.voiceMode = .isolate
    let topology = AudioProcessor.Topology(neuralDenoise: false, voiceIsolation: true)
    // `VoiceIsolationUnit.init` returns nil when the unit refuses the format; a unit built for
    // another channel count is refused by the stages themselves.
    let refusals: [(Double, Int) -> VoiceRendering?] = [{ _, _ in nil }, { _, _ in CountingVoice(channels: 1, latency: 64) }]
    for makeVoice in refusals {
        let rejected = AudioProcessorStages(topology: topology, sampleRate: 48_000, channels: 2, voiceMode: .isolate,
                                            makeDenoiser: { _, _ in nil }, makeVoice: makeVoice)
        #expect(!rejected.hasVoiceIsolation && rejected.latencyFrames == 0)
        var processor = AudioProcessor(edits: edits, rate: 48_000, channels: 2, stages: rejected)
        var filtered = AudioProcessor(edits: edits, rate: 48_000, channels: 2)
        #expect(!processor.usesVoiceIsolation && processor.latencyFrames == filtered.latencyFrames)
        var noise = TestNoise(seed: 21)
        let input = (0..<2_048).map { _ in Float(0.1 * noise.next()) }
        func run(_ chain: inout AudioProcessor) -> [Float] {
            var block = input
            block.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
                    mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                withUnsafeMutablePointer(to: &list) { chain.process(UnsafeMutableAudioBufferListPointer($0), frames: 1_024) }
            }
            return block
        }
        #expect(run(&processor) == run(&filtered))
        let engines = AudioCleanupEngines(neuralDenoise: processor.usesNeuralDenoise,
                                          voiceIsolation: processor.usesVoiceIsolation)
        #expect(engines.voiceTitle == "Voice filter")

        // The preview tap reports the same: no voice engine and only the limiter's latency.
        let client = AudioPlayerTap.makeClient(edits: edits, gain: 1, boundaries: .empty, channelLabels: nil, channels: 2,
                                               meterOutput: true, stages: rejected)
        client.prepare(maxFrames: 512, format: planarStereo)
        #expect(client.preparedEngines?.voiceIsolation == false)
        #expect(abs(client.latencySeconds - Double(filtered.latencyFrames) / 48_000) < 1e-9)
        client.unprepare()
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func boundaryTapRevalidatesEveryPreparedFormat() {
    let fade = AudioEditing.BoundaryFade(timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 256, timescale: 48_000)),
                                         isFadeIn: true)
    var plan = AudioEditing.BoundaryPlan()
    plan.fades = [fade]
    plan.fallbackFades = [fade]
    let client = AudioPlayerTap.makeClient(edits: AudioEdits(), gain: 1, boundaries: plan, channelLabels: nil,
                                           channels: nil, meterOutput: false, stages: nil, processes: false)
    var floatFormat = planarStereo
    floatFormat.mChannelsPerFrame = 1
    client.prepare(maxFrames: 512, format: floatFormat)
    #expect(client.format?.rate == 48_000 && client.issue == nil)
    client.unprepare()
    #expect(client.format == nil)

    // Int16 at another rate: the fade must not run, and the data must pass through untouched.
    let integer = AudioStreamBasicDescription(
        mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    client.prepare(maxFrames: 512, format: integer)
    #expect(client.format == nil && client.issue != nil && client.latencySeconds == 0)
    var samples = [Int16](repeating: 12_345, count: 512)
    let produced = samples.withUnsafeMutableBytes { raw -> Int in
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 1_024, mData: raw.baseAddress)
        var flags: MTAudioProcessingTapFlags = 0
        return client.process(frames: 512, output: list, flags: &flags) { count, _ in
            AudioTapPull(status: noErr, frames: count, flags: 0,
                         timeRange: CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue(count), timescale: 44_100)))
        }
    }
    #expect(produced == 512)
    #expect(samples.allSatisfy { $0 == 12_345 })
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

@Test(.fastTest, .timeLimit(.minutes(1)), .enabled(if: AudioNeuralDenoiser.isModelAvailable))
func denoiserJoinsTheChainOnlyWhenEveryChannelLoadsTheModel() {
    let partial = AudioProcessorStages(
        topology: .init(neuralDenoise: true, voiceIsolation: false), sampleRate: 48_000, channels: 2, voiceMode: .off,
        makeDenoiser: { rate, channels in
            AudioNeuralDenoiser(sampleRate: rate, channelCount: channels, amount: 0, vadGate: nil,
                                makeModel: { $0 == 1 ? nil : AudioNeuralDenoiser.makeModel() })
        }, makeVoice: { _, _ in nil })
    #expect(!partial.hasNeuralDenoise && partial.latencyFrames == 0)
    var edits = AudioEdits()
    edits.noiseReduction = 1
    var processor = AudioProcessor(edits: edits, rate: 48_000, channels: 2, applyLimiter: false, stages: partial)
    #expect(!processor.usesNeuralDenoise && processor.latencyFrames == 0)
    // The expander still works: quiet steady noise is pushed down.
    var noise = TestNoise(seed: 3)
    var signal = (0..<48_000).flatMap { _ -> [Float] in let v = Float(0.002 * noise.next()); return [v, v] }
    let before = signal[48_000...].map { Double($0 * $0) }.reduce(0, +)
    signal.withUnsafeMutableBytes { raw in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
            mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
        withUnsafeMutablePointer(to: &list) { processor.process(UnsafeMutableAudioBufferListPointer($0), frames: 48_000) }
    }
    let after = signal[48_000...].map { Double($0 * $0) }.reduce(0, +)
    #expect(after < before * 0.5)
}

@Test(.fastTest, .timeLimit(.minutes(1)), .enabled(if: VoiceIsolationUnit.isAvailable(channels: 2)))
func voiceUnitServesSplitPullsPerChannel() throws {
    let unit = try #require(VoiceIsolationUnit(sampleRate: 48_000, channels: 2))
    let stride = 512
    var planar = [Float](repeating: 0, count: 2 * stride)
    for frame in 0..<300 {
        planar[frame] = Float(frame)
        planar[stride + frame] = -Float(frame) - 1
    }
    let storage = UnsafeMutablePointer<Float>.allocate(capacity: 2 * 300)
    defer { storage.deallocate() }
    let list = AudioBufferList.allocate(maximumBuffers: 2)
    defer { free(list.unsafeMutablePointer) }
    planar.withUnsafeBufferPointer { input in
        unit.beginBlock(input.baseAddress!, stride: stride, frames: 300)
        // A first pull of 120 frames into the caller's buffers, then 180 frames into the unit's own.
        for channel in 0..<2 {
            list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 480,
                                        mData: UnsafeMutableRawPointer(storage + channel * 300))
        }
        #expect(unit.provideInput(frames: 120, to: list) == noErr)
        let left = storage
        let right = storage + 300
        #expect(left[0] == 0 && left[119] == 119 && right[0] == -1 && right[119] == -120)
        for channel in 0..<2 { list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil) }
        #expect(unit.provideInput(frames: 180, to: list) == noErr)
        let secondLeft = list[0].mData!.assumingMemoryBound(to: Float.self)
        let secondRight = list[1].mData!.assumingMemoryBound(to: Float.self)
        #expect(secondLeft[0] == 120 && secondLeft[179] == 299 && secondRight[0] == -121 && secondRight[179] == -300)
        // Past the block the unit reads silence; a too-small caller buffer is an error.
        #expect(unit.provideInput(frames: 10, to: list) == noErr && secondLeft[0] == 0)
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: UnsafeMutableRawPointer(storage))
        #expect(unit.provideInput(frames: 10, to: list) != noErr)
        unit.endBlock()
    }
}

// MARK: - Crossfades

@Test(.fastTest, .timeLimit(.minutes(1))) func crossfadesUseWholeFramesInEverySlice() {
    let rate = 48_000.0
    let half = 240
    // A join at a fractional 29.97 fps frame time: 37 × 1001/30000 s = 59 259.2 frames.
    let join = CMTime(value: 37 * 1_001, timescale: 30_000)
    let joinFrame = 59_259
    func outgoing(_ frame: Int) -> Float { Float(0.3 * sin(Double(frame) * 0.01)) }
    func incoming(_ frame: Int) -> Float { Float(0.3 * cos(Double(frame) * 0.013)) }
    var plan = AudioEditing.BoundaryPlan()
    plan.sampleRate = rate
    plan.channels = 1
    // Many distant joins before the real one exercise the ordered search.
    plan.crossfades = (0..<1_000).map { index in
        AudioEditing.BoundaryCrossfade(join: CMTime(value: CMTimeValue(index * 50), timescale: 48_000), halfFrames: 10,
                                       incoming: [Float](repeating: 0, count: 10), outgoing: [Float](repeating: 0, count: 10))
    } + [AudioEditing.BoundaryCrossfade(join: join, halfFrames: half,
                                         incoming: ((joinFrame - half)..<joinFrame).map(incoming),
                                         outgoing: (joinFrame..<(joinFrame + half)).map(outgoing))]
    let start = joinFrame - 600
    let original = (start..<(joinFrame + 600)).map { $0 < joinFrame ? outgoing($0) : incoming($0) }
    func render(slices: [Int]) -> [Float] {
        var samples = original
        var offset = 0
        for count in slices {
            samples.withUnsafeMutableBufferPointer { buffer in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(count * 4),
                    mData: UnsafeMutableRawPointer(buffer.baseAddress! + offset)))
                withUnsafeMutablePointer(to: &list) {
                    AudioEditing.applyBoundaries(plan, to: UnsafeMutableAudioBufferListPointer($0), frames: count,
                                                 start: CMTime(value: CMTimeValue(start + offset), timescale: 48_000), rate: rate)
                }
            }
            offset += count
        }
        return samples
    }
    let whole = render(slices: [1_200])
    let single = render(slices: [Int](repeating: 1, count: 1_200))
    #expect(whole == single)
    // The overlap is centred on the rounded join frame, with the incoming handle just before it.
    for frame in (joinFrame - half)..<(joinFrame + half) {
        let progress = (Double(frame - (joinFrame - half)) + 0.5) / Double(2 * half)
        let expected = Float(cos(progress * .pi / 2)) * outgoing(frame) + Float(sin(progress * .pi / 2)) * incoming(frame)
        #expect(abs(whole[frame - start] - expected) < 1e-5)
    }
    #expect(whole[joinFrame - half - 1 - start] == outgoing(joinFrame - half - 1))
    #expect(whole[joinFrame + half - start] == incoming(joinFrame + half))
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
        try (0..<count).map { try sampleBuffer(tone, channels: 1, at: Int64($0 * 256)) }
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
    let short = ProcessedAudioStream(source: FakeAudioSource(buffers: [try sampleBuffer(Array(tone.prefix(10)), channels: 1, at: 0)]),
                                     renderer: try renderer())
    var frames = 0
    while let sample = try short.next() { frames += sample.numSamples }
    #expect(frames == 10)
    // A clean end with no audio produces nothing and no error.
    let empty = ProcessedAudioStream(source: FakeAudioSource(buffers: []), renderer: try renderer())
    #expect(try empty.next() == nil)
}

// MARK: - Loudness targets

@Test(.fastTest, .timeLimit(.minutes(1))) func presetDefaultsAreSeparateFromAnExplicitPodcastTarget() throws {
    #expect(ProductionExport.defaultLoudnessTarget(forPreset: "youtube-1080p") == .social)
    #expect(ProductionExport.defaultLoudnessTarget(forPreset: "instagram-reel") == .social)
    #expect(ProductionExport.defaultLoudnessTarget(forPreset: "whatsapp-480p") == .social)
    #expect(ProductionExport.defaultLoudnessTarget(forPreset: "high-def-video") == .podcast)
    #expect(ProductionExport.defaultLoudnessTarget(forPreset: "custom") == .podcast)

    var automatic = AudioEdits()
    automatic.normalizeLoudness = true
    #expect(automatic.loudnessTarget == nil)
    #expect(automatic.resolvingLoudnessTarget(.social).loudnessTarget == .social)
    var podcast = automatic
    podcast.loudnessTarget = .podcast
    #expect(podcast.resolvingLoudnessTarget(.social).loudnessTarget == .podcast)
    #expect(podcast != automatic)

    // Version 2 coding keeps Automatic distinct from Podcast.
    for edits in [automatic, podcast] {
        let decoded = try JSONDecoder().decode(AudioEdits.self, from: try JSONEncoder().encode(edits))
        #expect(decoded == edits)
    }
    #expect(String(decoding: try JSONEncoder().encode(automatic), as: UTF8.self).contains(#""loudnessTarget":"automatic""#))
    #expect(!String(decoding: try JSONEncoder().encode(AudioEdits()), as: UTF8.self).contains("loudnessTarget"))
    // Version 1 settings: a normalized track without a target meant −16 LUFS and keeps it.
    let legacy = try JSONDecoder().decode(AudioEdits.self, from: Data(
        #"{"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":true,"gainDB":0,"bassDB":0,"midDB":0,"trebleDB":0,"noiseReduction":0,"voiceMode":"off"}"#.utf8))
    #expect(legacy.loudnessTarget == .podcast)
    let legacyOff = try JSONDecoder().decode(AudioEdits.self, from: Data(
        #"{"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":false,"gainDB":0,"bassDB":0,"midDB":0,"trebleDB":0,"noiseReduction":0,"voiceMode":"off"}"#.utf8))
    #expect(legacyOff == AudioEdits())
    let legacyBroadcast = try JSONDecoder().decode(AudioEdits.self, from: Data(
        #"{"normalizeLoudness":true,"loudnessTarget":"broadcast"}"#.utf8))
    #expect(legacyBroadcast.loudnessTarget == .broadcast)

    // Automation replays Automatic, an explicit Podcast and steps recorded before Automatic existed.
    for (before, after) in [(AudioEdits(), automatic), (automatic, podcast), (podcast, automatic)] {
        var from = Grade()
        from.audio = before
        var to = Grade()
        to.audio = after
        let step = try #require(try AutomationStep.capture(before: from, after: to, title: "Loudness"))
        let replayed = try AutomationWorkflow(name: "Loudness", steps: [step]).prepared(availableStyles: [:])
            .apply(to: from, isVideo: true)
        #expect(replayed.audio == after)
    }
    let oldStep = try JSONDecoder().decode(AudioEdits.Change.self, from: Data(#"{"loudnessTarget":"podcast"}"#.utf8))
    var replayed = automatic
    oldStep.apply(to: &replayed)
    #expect(replayed.loudnessTarget == .podcast)
}
