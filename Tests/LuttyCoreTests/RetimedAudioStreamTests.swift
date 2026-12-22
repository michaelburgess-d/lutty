import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RetimedAudioStreamTests {
    private let sampleRate: Double = 48_000

    @Test func unitRunsTrimOverlapsAndKeepExactSilenceAndDipsAfterASeek() throws {
        let plan = try makePlan([
            segment(edited: 0..<7_200, source: 0..<7_200),
            segment(.freeze, edited: 7_200..<7_600, source: 7_200..<7_200),
            segment(edited: 7_600..<10_400, source: 7_200..<10_000),
        ], track: 600..<10_000)
        let first = try [
            constant(0.2, in: 598..<1_100),
            constant(0.4, in: 1_095..<1_400),
            constant(0.6, in: 1_410..<7_300),
        ]
        let second = try [constant(0.8, in: 7_198..<10_010)]
        var requests: [Range<Int64>] = []
        let feed = try RetimedAudioPreviewFeed(plan: plan, delivery: delivery()) { range in
            requests.append(range)
            return FixtureReader(range.upperBound == 7_200 ? first : second)
        }
        let reader = try feed.start(at: 0)
        defer { reader.cancel() }
        let whole = try readPreview(reader, from: 0, through: 10_400)
        #expect(requests == [600..<7_200, 7_200..<10_000])
        #expect(whole[..<600].allSatisfy { $0 == 0 })
        #expect(whole[1_099] == 0.2)
        #expect(whole[1_100] == 0.4)
        #expect(whole[1_400..<1_410].allSatisfy { $0 == 0 })
        #expect(whole[1_410] == 0.6)
        #expect(whole[6_800] == 0.6)
        #expect(whole[7_200..<7_600].allSatisfy { $0 == 0 })
        #expect(whole[7_600] == 0)
        #expect(whole[8_100] == 0.8)

        let outgoing = try #require(plan.runs.first { $0.sourceFrames?.upperBound == 7_200 })
        let incoming = try #require(plan.runs.first { $0.sourceFrames?.lowerBound == 7_200 })
        try #require(outgoing.fadeOutFrames > 0)
        try #require(incoming.fadeInFrames > 0)
        let outPosition = outgoing.fadeOutFrames / 2
        let outProgress = Double(outPosition) / Double(outgoing.fadeOutFrames)
        #expect(abs(whole[7_200 - outgoing.fadeOutFrames + outPosition] - 0.6 * Float(cos(outProgress * .pi / 2))) < 1e-6)
        let inPosition = incoming.fadeInFrames / 2
        let inProgress = Double(inPosition) / Double(incoming.fadeInFrames)
        #expect(abs(whole[7_600 + inPosition] - 0.8 * Float(sin(inProgress * .pi / 2))) < 1e-6)

        for start: Int64 in [100, 1_097, 1_403, 7_195, 7_350, 7_650, 10_400] {
            let seek = try feed.start(at: start)
            defer { seek.cancel() }
            #expect(try readPreview(seek, from: start, through: 10_400) == Array(whole[Int(start)...]))
        }
        #expect(requests.contains(1_097..<7_200))
        #expect(requests.contains(7_250..<10_000))

        // A source that ends early is padded, and one that runs on is cut off.
        let short = try makePlan([segment(edited: 0..<80, source: 1_000..<1_080)], track: 0..<2_000)
        let start = try constant(0.5, in: 1_000..<1_010), beyond = try constant(0.75, in: 1_100..<1_110)
        for buffers in [[start], [start, beyond]] {
            let decoder = FixtureReader(buffers)
            let read = try RetimedAudioPreviewFeed(plan: short, delivery: delivery()) { _ in decoder }.start(at: 0)
            defer { read.cancel() }
            #expect(try readPreview(read, from: 0, through: 80)[10...].allSatisfy { $0 == 0 })
            #expect(decoder.reads == 2)
        }
    }

    /// A seek reads from a run-up of at most 9,600 edited frames, so that the pitch processor has settled.
    @Test func aSeekStartsFromTheExactSourceFrameAndPlaysTheSameSound() async throws {
        let speed = try #require(RationalRate(numerator: 2, denominator: 3))
        let slowed = try makePlan([segment(edited: 0..<30_003, source: 3_000..<23_002, rate: speed)], track: 0..<25_000)
        let tone = try makePCMSampleBuffer((0..<22_000).map { Float(0.1 * sin(Double($0) * 0.07)) }, at: 2_000)
        var requests: [Range<Int64>] = []
        let feed = try RetimedAudioPreviewFeed(plan: slowed, delivery: delivery()) { range in
            requests.append(range)
            return FixtureReader([tone])
        }
        let seek = try feed.start(at: 16_001)
        defer { seek.cancel() }
        let output = try readPreview(seek, from: 16_001, through: 30_003)
        #expect(output.allSatisfy { $0.isFinite } && output.contains { abs($0) > 0.01 })
        // 16,001 − 9,600 edited frames, at exactly 2/3 and rounded down.
        #expect(requests == [7_267..<23_002])

        let nearStart = try feed.start(at: 144)
        let hadSound = try nearStart.next { _, frame in #expect(frame == 144) }
        #expect(hadSound && requests.last == 3_000..<23_002)
        nearStart.cancel()
        #expect(try !nearStart.next { _, _ in Issue.record("Unexpected sound after cancelling") })

        // A track that starts 100.25 source frames late doesn't move the run-up: edited frame 4,400 is source frame 70,400.
        let fast = try #require(RationalRate(numerator: 16, denominator: 1))
        let late = try RetimedAudioPlan(
            segments: [segment(edited: 0..<20_000, source: 0..<320_000, rate: fast)],
            trackRange: CMTimeRange(start: CMTime(value: 401, timescale: 192_000), end: time(320_000)), sampleRate: sampleRate)
        requests = []
        let lateFeed = try RetimedAudioPreviewFeed(plan: late, delivery: delivery()) { range in
            requests.append(range)
            return FixtureReader([])
        }
        let lateSeek = try lateFeed.start(at: 14_000)
        defer { lateSeek.cancel() }
        let hadNext = try lateSeek.next { _, frame in #expect(frame == 14_000) }
        #expect(hadNext && requests == [70_400..<320_000])

        try await expectSameSoundAfterASeekInResampledSource()
    }

    /// A 44.1 kHz file is resampled to 48 kHz. A seek must land on the same resampler phase as playing from the start.
    private func expectSameSoundAfterASeekInResampledSource() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "RetimedAudioPhase-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let sourceRate = 44_100.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sourceRate, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        pcm.frameLength = pcm.frameCapacity
        let samples = try #require(pcm.floatChannelData?[0])
        for frame in 0..<Int(pcm.frameLength) { samples[frame] = Float(0.1 * sin(2 * .pi * 550 * Double(frame) / sourceRate)) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: pcm)
        }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let plan = try RetimedAudioPlan(segments: [segment(edited: 0..<23_765, source: 12_119..<35_884)],
                                        trackRange: try await track.load(.timeRange), sampleRate: sampleRate)
        let feed = try RetimedAudioPreviewFeed(asset: asset, track: track, plan: plan, delivery: delivery(),
                                               sourceSampleRate: sourceRate)
        let whole = try feed.start(at: 0), seek = try feed.start(at: 9_250)
        defer {
            whole.cancel()
            seek.cancel()
        }
        let expected = try readPreview(whole, from: 0, through: 23_765)
        #expect(expected.contains { abs($0) > 0.05 })
        #expect(try readPreview(seek, from: 9_250, through: 23_765) == Array(expected[9_250...]))
    }

    @Test(arguments: [false, true])
    func timePitchCannotReadPrimingOrTailFromAdjacentSourceFrames(fractionalLead: Bool) throws {
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        let first = fractionalLead ? 4_001 : 4_000
        let trackStart = fractionalLead ? CMTime(value: 16_001, timescale: 192_000) : .zero
        let plan = try RetimedAudioPlan(
            segments: [segment(edited: 0..<48_000, source: 4_000..<28_000, rate: slow)],
            trackRange: CMTimeRange(start: trackStart, end: time(32_000)), sampleRate: sampleRate)
        // The decoder returns a buffer spanning both edges, including the sample just before a fractional cut.
        let samples: [Float] = (0..<32_000).map { (first..<28_000).contains($0) ? 0 : 0.5 }
        let buffer = try makePCMSampleBuffer(samples, at: 0)
        let feed = try RetimedAudioPreviewFeed(plan: plan, delivery: delivery()) { range in
            #expect(range == Int64(first)..<28_000)
            return FixtureReader([buffer])
        }
        let reader = try feed.start(at: 0)
        defer { reader.cancel() }
        let output = try readPreview(reader, from: 0, through: 48_000)
        #expect(output.allSatisfy { $0 == 0 })
    }

    @Test func processedExportAndPreviewFeedMatchFromTimelineStart() throws {
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        let fast = try #require(RationalRate(numerator: 2, denominator: 1))
        let plan = try makePlan([
            segment(edited: 0..<3_000, source: 0..<3_000),
            segment(edited: 3_000..<27_000, source: 3_000..<15_000, rate: slow),
            segment(.freeze, edited: 27_000..<28_000, source: 15_000..<15_000),
            segment(edited: 28_000..<37_000, source: 15_000..<33_000, rate: fast),
        ], track: 0..<33_000)
        let samples = (0..<33_000).flatMap { frame -> [Float] in
            [Float(0.1 * sin(Double(frame) * 0.07)), Float(0.07 * cos(Double(frame) * 0.11))]
        }
        let buffer = try makePCMSampleBuffer(samples, at: 0, channels: 2)
        let clean = delivery(channels: 2)
        let factory: RetimedAudioReaderFactory = { _ in FixtureReader([buffer]) }
        var edits = AudioEdits()
        edits.gainDB = -3
        let exportChain = try AudioExportRenderer(edits: edits, gain: 1, delivery: clean, channelLabels: nil, limits: false)
        let previewChain = try AudioExportRenderer(edits: edits, gain: 1, delivery: clean, channelLabels: nil, limits: false)
        let source = try RetimedAudioSampleSource(plan: plan, delivery: clean, makeReader: factory)
        let stream = ProcessedAudioStream(source: source, renderer: exportChain)
        var rendered: [Float] = []
        while let sample = try stream.next() {
            #expect(sample.presentationTimeStamp == time(Int64(rendered.count / 2)))
            try sample.withAudioBufferList { buffers, _ in
                let data = try #require(buffers.first?.mData?.assumingMemoryBound(to: Float.self))
                rendered.append(contentsOf: UnsafeBufferPointer(start: data, count: sample.numSamples * 2))
            }
        }
        #expect(source.completed)

        let preview = try RetimedAudioPreviewFeed(plan: plan, delivery: clean, makeReader: factory)
        let reader = try preview.start(at: 0)
        defer { reader.cancel() }
        var played: [Float] = []
        let collect: AudioExportRenderer.Sink = { block, frame in
            #expect(frame == Int64(played.count / 2))
            played.append(contentsOf: block)
        }
        while try reader.next({ block, frame in try previewChain.render(block, at: frame, into: collect) }) {}
        try previewChain.finish(into: collect)
        #expect(rendered.count == 37_000 * 2)
        #expect(rendered.count == played.count)
        #expect(zip(rendered, played).allSatisfy { actual, expected in abs(actual - expected) < 1e-6 })
    }

    @Test func aSilentShotKeepsTheSoundOfTheDissolvesAroundIt() throws {
        let segments = [
            segment(edited: 0..<48_000, source: 0..<48_000),
            segment(edited: 48_000..<96_000, source: 60_000..<108_000),
            segment(edited: 96_000..<144_000, source: 120_000..<168_000, audio: .mute),
        ]
        let transitions = [transition(at: 48_000, crossfade: 0.4), transition(at: 96_000, crossfade: 0.4)]
        let plan = try makePlan(segments, track: 0..<200_000, transitions: transitions)
        let feed = try RetimedAudioPreviewFeed(plan: plan, delivery: delivery()) { _ in
            FixtureReader([try self.constant(0.5, in: 0..<200_000)])
        }
        let reader = try feed.start(at: 0)
        defer { reader.cancel() }
        let sound = try readPreview(reader, from: 0, through: 144_000)
        #expect(sound[30_000] == 0.5)
        // Both shots at equal power in the middle of the dissolve.
        #expect(abs(sound[48_000] - 0.5 * Float(2).squareRoot()) < 1e-3)
        #expect(sound[70_000] == 0.5)
        // The sound before the silent shot fades across the join, and nothing else is heard in that shot.
        #expect(abs(sound[96_000] - 0.5 * Float(0.5).squareRoot()) < 1e-3)
        #expect(sound[105_600...].allSatisfy { $0 == 0 })

        for start: Int64 in [40_000, 50_001, 100_000, 120_000] {
            let seek = try feed.start(at: start)
            defer { seek.cancel() }
            #expect(try readPreview(seek, from: start, through: 144_000) == Array(sound[Int(start)...]))
        }
        // The preview carrier must have audio wherever the fade is heard.
        #expect(plan.audible.map { $0.edited } == [0..<48_000, 48_000..<96_000, 96_000..<105_600])
    }

    @Test func soundThatStartsEarlySurvivesASpeedChange() throws {
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let segments = [
            segment(edited: 0..<48_000, source: 0..<96_000, rate: double),
            segment(edited: 48_000..<96_000, source: 150_000..<198_000),
        ]
        let plan = try makePlan(segments, track: 0..<300_000,
                                transitions: [transition(at: 48_000, crossfade: 0.1, split: -0.25)])
        let voices = try #require(plan.voices)
        // Centred 12,000 frames before the cut, 2,400 frames each side.
        #expect(voices[1].run.editedFrames == 33_600..<96_000)
        #expect(voices[1].run.sourceFrames == 135_600..<198_000)
        #expect(voices[1].gain(at: 33_599) == 0)
        #expect(voices[1].gain(at: 38_400) == 1)
        #expect(voices[0].run.editedFrames == 0..<48_000)
        #expect(voices[0].gain(at: 38_400) == 0)

        let trailing = try makePlan(segments, track: 0..<300_000, transitions: [transition(at: 48_000, crossfade: 0.2)])
        let outgoing = try #require(trailing.voices?.first)
        #expect(outgoing.run.editedFrames == 0..<52_800)
        #expect(outgoing.run.sourceFrames == 0..<105_600)

        // Only 1,000 frames come before the last shot's start, so its fade is that long on each side of the join.
        let short = [
            segment(edited: 0..<48_000, source: 0..<48_000),
            segment(edited: 48_000..<96_000, source: 60_000..<108_000, audio: .mute),
            segment(edited: 96_000..<144_000, source: 1_000..<49_000),
        ]
        let dissolved = try makePlan(short, track: 0..<108_000, transitions: [
            transition(at: 48_000, crossfade: 0.4), transition(at: 96_000, crossfade: 0.4),
        ])
        #expect(dissolved.voices?.last?.run.editedFrames == 95_000..<144_000)
        #expect(dissolved.voices?.last?.fadeIn == RetimedAudioPlan.Voice.Fade(start: 95_000, end: 97_000))
        let plain = try makePlan(short, track: 0..<108_000)
        #expect(plain.voices == nil && plain.runs == dissolved.runs)
    }

    private func transition(at frame: Int64, crossfade: Double, split: Double = 0) -> ResolvedTransitionSpan {
        let incoming = UUID()
        return ResolvedTransitionSpan(
            incomingSectionID: incoming, outgoingSectionID: UUID(),
            transition: TimelineTransition(incomingSectionID: incoming, duration: 0.4, audioSplitOffset: split),
            joinEditedTime: time(frame).seconds, joinTime: time(frame), effectiveDuration: 0.4,
            effectiveAudioCrossfade: crossfade, effectiveAudioSplitOffset: split, wasClampedByHandles: false)
    }

    private func time(_ frame: Int64) -> CMTime { CMTime(value: frame, timescale: CMTimeScale(sampleRate)) }

    private func segment(_ kind: TimelineSegment.Kind = .clip, edited: Range<Int64>,
                         source: Range<Int64>, rate: RationalRate? = nil,
                         audio: SegmentAudioSpeedMode = .keepPitch) -> TimelineSegment {
        TimelineSegment(kind: kind, rationalRate: rate, audioMode: audio,
                        startTime: time(edited.lowerBound), endTime: time(edited.upperBound),
                        sourceStartTime: time(source.lowerBound), sourceEndTime: time(source.upperBound))
    }

    private func makePlan(_ segments: [TimelineSegment], track: Range<Int64>,
                          transitions: [ResolvedTransitionSpan] = []) throws -> RetimedAudioPlan {
        try RetimedAudioPlan(segments: segments, trackRange: CMTimeRange(start: time(track.lowerBound), end: time(track.upperBound)),
                             sampleRate: sampleRate, transitions: transitions)
    }

    private func delivery(channels: Int = 1) -> AudioDeliveryFormat {
        AudioDeliveryFormat(sampleRate: sampleRate, sourceChannels: channels, outputChannels: channels,
                            ceilingDB: -1, sourceLayout: nil, aac: nil)
    }

    private func readPreview(_ reader: AudioPreviewFeedReader, from start: Int64, through end: Int64,
                             channels: Int = 1) throws -> [Float] {
        var result: [Float] = []
        var position = start
        while try reader.next({ samples, frame in
            #expect(frame == position)
            let count = samples.count / channels
            try #require((1...4_096).contains(count))
            position += Int64(count)
            try #require(position <= end)
            result.append(contentsOf: samples)
        }) {}
        #expect(position == end)
        return result
    }

    private func constant(_ value: Float, in range: Range<Int64>) throws -> CMSampleBuffer {
        try makePCMSampleBuffer([Float](repeating: value, count: range.count), at: range.lowerBound)
    }

    private final class FixtureReader: AudioSampleSource {
        private let buffers: [CMSampleBuffer]
        private(set) var reads = 0
        private var cancelled = false
        var completed: Bool { reads > buffers.count && !cancelled }
        var error: Error? { nil }

        init(_ buffers: [CMSampleBuffer]) { self.buffers = buffers }

        func start() throws {}

        func next() -> CMSampleBuffer? {
            defer { reads += 1 }
            return reads < buffers.count ? buffers[reads] : nil
        }

        func cancel() { cancelled = true }
    }
}
