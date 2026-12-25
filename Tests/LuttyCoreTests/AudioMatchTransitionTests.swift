@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private enum Support {
    static func drain(_ source: AudioSampleSource, channels: Int) throws -> [Float] {
        defer { source.cancel() }
        try source.start()
        var output: [Float] = []
        while let sample = source.next() {
            try sample.withAudioBufferList { buffers, _ in
                guard let first = buffers.first,
                      let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
                let count = min(sample.numSamples, Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size))
                output.append(contentsOf: UnsafeBufferPointer(start: data, count: count * channels))
            }
        }
        if let error = source.error { throw error }
        try #require(source.completed)
        return output
    }

    static func expectProfilesClose(
        _ lhs: AudioMatchProfile,
        _ rhs: AudioMatchProfile,
        tolerance: Double
    ) throws {
        #expect(lhs.frameCount == rhs.frameCount)
        #expect(lhs.clipClass == rhs.clipClass)
        try expectOptionalClose(lhs.integratedLUFS, rhs.integratedLUFS, tolerance: tolerance)
        try expectOptionalClose(lhs.speechLUFS, rhs.speechLUFS, tolerance: tolerance)
        try expectOptionalClose(lhs.noiseFloorLUFS, rhs.noiseFloorLUFS, tolerance: tolerance)
        try expectOptionalClose(lhs.truePeakDBTP, rhs.truePeakDBTP, tolerance: tolerance)
        #expect(abs(lhs.speechFraction - rhs.speechFraction) <= tolerance)
        #expect(abs(lhs.rumbleRatio - rhs.rumbleRatio) <= tolerance)
        if let lb = lhs.bandLevelsDB, let rb = rhs.bandLevelsDB {
            for band in AudioEdits.EQBand.allCases {
                #expect(abs(lb[band] - rb[band]) <= tolerance)
            }
        } else {
            #expect(lhs.bandLevelsDB == nil && rhs.bandLevelsDB == nil)
        }
    }

    static func expectOptionalClose(_ lhs: Double?, _ rhs: Double?, tolerance: Double) throws {
        switch (lhs, rhs) {
        case let (a?, b?):
            #expect(abs(a - b) <= tolerance)
        case (nil, nil):
            break
        default:
            Issue.record("Expected optional values to match (\(String(describing: lhs)) vs \(String(describing: rhs))).")
        }
    }

    final class FixtureSource: AudioSampleSource {
        private var buffers: ArraySlice<CMSampleBuffer>
        private(set) var completed = false
        var error: Error? { nil }

        init(_ buffers: [CMSampleBuffer]) { self.buffers = buffers[...] }

        func start() throws {}

        func next() -> CMSampleBuffer? {
            completed = buffers.isEmpty
            return buffers.popFirst()
        }

        func cancel() {}
    }
}

/// Match Audio once measured clips as if every cut were plain, and so matched a level the export doesn't have.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioMatchTransitionTests {
    private let rate: Double = 16_000

    @Test func retimedSoundIsMeasuredAsItIsExported() throws {
        try measuresTransitions()
        try measuresGapsHoldsAndALateTrackAsSilence()
    }

    private func measuresTransitions() throws {
        func time(_ frame: Int64) -> CMTime { CMTime(value: frame, timescale: CMTimeScale(rate)) }
        func shot(edited: Range<Int64>, source: Range<Int64>, audio: SegmentAudioSpeedMode = .keepPitch) -> TimelineSegment {
            TimelineSegment(kind: .clip, audioMode: audio, startTime: time(edited.lowerBound), endTime: time(edited.upperBound),
                            sourceStartTime: time(source.lowerBound), sourceEndTime: time(source.upperBound))
        }
        func transition(at frame: Int64, split: Double) -> ResolvedTransitionSpan {
            let incoming = UUID()
            return ResolvedTransitionSpan(
                incomingSectionID: incoming, outgoingSectionID: UUID(),
                transition: TimelineTransition(incomingSectionID: incoming, duration: 0.1, audioSplitOffset: split),
                joinEditedTime: time(frame).seconds, joinTime: time(frame), effectiveDuration: 0.1,
                effectiveAudioCrossfade: 0.1, effectiveAudioSplitOffset: split, wasClampedByHandles: false)
        }
        // The second shot's sound starts 0.2 s early, inside the loud part that was cut out.
        // The last shot is silent, and the sound before it fades across the cut.
        let segments = [shot(edited: 0..<8_000, source: 0..<8_000), shot(edited: 8_000..<16_000, source: 12_000..<20_000),
                        shot(edited: 16_000..<20_000, source: 24_000..<28_000, audio: .mute)]
        let transitions = [transition(at: 8_000, split: -0.2), transition(at: 16_000, split: 0)]
        let samples = (0..<28_000).map { frame in
            Float(((8_000..<12_000).contains(frame) ? 0.5 : 0.05) * sin(2 * .pi * 997 * Double(frame) / rate))
        }
        let buffer = try makePCMSampleBuffer(samples, at: 0, rate: rate)
        let delivery = AudioDeliveryFormat(sampleRate: rate, sourceChannels: 1, outputChannels: 1,
                                           ceilingDB: AudioTruePeak.defaultCeilingDB, sourceLayout: nil, aac: nil)
        func plan(_ transitions: [ResolvedTransitionSpan]) throws -> RetimedAudioPlan {
            try RetimedAudioPlan(segments: segments, trackRange: CMTimeRange(start: .zero, end: time(28_000)),
                                 sampleRate: rate, transitions: transitions)
        }
        let edited = try plan(transitions)
        #expect(edited.voices != nil)
        let measured = try AudioMatchEditedPCM.measure(plan: edited, delivery: delivery) { _ in Support.FixtureSource([buffer]) }
        let exported = try Support.drain(
            RetimedAudioSampleSource(plan: edited, delivery: delivery) { _ in Support.FixtureSource([buffer]) }, channels: 1)
        #expect(exported.count == 20_000)
        #expect(measured.frameCount == 20_000)
        try Support.expectProfilesClose(
            measured, AudioMatchProfile.measure(interleaved: exported, sampleRate: rate, channels: 1), tolerance: 1e-9)

        let plain = try AudioMatchEditedPCM.measure(plan: plan([]), delivery: delivery) { _ in Support.FixtureSource([buffer]) }
        let measuredLUFS = try #require(measured.integratedLUFS)
        let plainLUFS = try #require(plain.integratedLUFS)
        #expect(measuredLUFS > plainLUFS + 3)
    }

    private func measuresGapsHoldsAndALateTrackAsSilence() throws {
        func time(_ frame: Int64) -> CMTime { CMTime(value: frame, timescale: CMTimeScale(rate)) }
        func segment(_ kind: TimelineSegment.Kind, edited: Range<Int64>, source: Range<Int64>) -> TimelineSegment {
            TimelineSegment(kind: kind, startTime: time(edited.lowerBound), endTime: time(edited.upperBound),
                            sourceStartTime: time(source.lowerBound), sourceEndTime: time(source.upperBound))
        }
        // The track starts 0.1 s into the first shot.
        let plan = try RetimedAudioPlan(segments: [
            segment(.clip, edited: 0..<8_000, source: 0..<8_000), segment(.gap, edited: 8_000..<12_000, source: 8_000..<12_000),
            segment(.freeze, edited: 12_000..<16_000, source: 12_000..<12_000),
            segment(.clip, edited: 16_000..<20_000, source: 12_000..<16_000),
        ], trackRange: CMTimeRange(start: time(1_600), end: time(16_000)), sampleRate: rate)
        let delivery = AudioDeliveryFormat(sampleRate: rate, sourceChannels: 1, outputChannels: 1,
                                           ceilingDB: AudioTruePeak.defaultCeilingDB, sourceLayout: nil, aac: nil)
        let samples = (1_600..<16_000).map { Float(0.2 * sin(2 * .pi * 997 * Double($0) / rate)) }
        let buffer = try makePCMSampleBuffer(samples, at: 1_600, rate: rate)
        var opened: [Range<Int64>] = []
        func measure(_ range: CMTimeRange? = nil) throws -> AudioMatchProfile {
            opened = []
            return try AudioMatchEditedPCM.measure(plan: plan, delivery: delivery, editedRange: range) {
                opened.append($0)
                return Support.FixtureSource([buffer])
            }
        }

        let whole = try measure()
        #expect(opened == [1_600..<8_000, 12_000..<16_000], "only the shots read the source")
        let exported = try Support.drain(
            RetimedAudioSampleSource(plan: plan, delivery: delivery) { _ in Support.FixtureSource([buffer]) }, channels: 1)
        try Support.expectProfilesClose(
            whole, AudioMatchProfile.measure(interleaved: exported, sampleRate: rate, channels: 1), tolerance: 1e-12)
        #expect(whole.frameCount == 20_000)

        let silence = try measure(CMTimeRange(start: time(8_000), end: time(16_000)))
        #expect(opened.isEmpty)
        #expect(silence.clipClass == .silent && silence.frameCount == 8_000)
        #expect(silence.integratedLUFS == nil && silence.truePeakDBTP == nil)
    }
}

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct AudioMatchTransitionMediaTests {
    @Test func aClipIsMeasuredWithTheSoundItsTransitionsBringIn() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyMatchTransitions-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Only the part cut out is loud. The second shot's sound starts 0.1 s early, inside it.
        let source = try await makeAudioClip(in: directory, name: "source", seconds: 1) { frame, _ in
            Float(((19_200..<28_800).contains(frame) ? 0.5 : 0.05) * sin(2 * .pi * 997 * Double(frame) / 48_000))
        }
        let duration = CMTime(value: 1, timescale: 1)
        var plain = TimelineEdits()
        let split = plain.split(at: 0.4, sourceDuration: 1)
        let removed = try #require(split)
        _ = plain.split(at: 0.6, sourceDuration: 1)
        let deleted = plain.delete(segmentID: removed, sourceDuration: 1)
        #expect(deleted)
        let incoming = try #require(plain.segments(sourceDuration: 1).last?.sectionID)
        var retimed = plain
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        let slowed = retimed.setSpeed(segmentID: incoming, rate: halfSpeed, sourceDuration: duration)
        #expect(slowed)

        let cache = AnalysisCache(directory: directory.appending(path: "cache", directoryHint: .isDirectory))
        for timeline in [plain, retimed] {
            var edited = timeline
            edited.transitions = [TimelineTransition(
                incomingSectionID: incoming, duration: 0, audioCrossfadeDuration: 0.02, audioSplitOffset: -0.1)]
            let before = try await AudioMatchProfiler.profile(url: source, timeline: timeline, cache: cache)
            let after = try await AudioMatchProfiler.profile(url: source, timeline: edited, cache: cache)
            #expect(!after.cacheHit)
            #expect(after.profile.frameCount == before.profile.frameCount)
            let beforeLUFS = try #require(before.profile.integratedLUFS)
            let afterLUFS = try #require(after.profile.integratedLUFS)
            #expect(afterLUFS > beforeLUFS + 3)
        }

        // A saved measurement is not used once the sound has changed.
        func key(_ timeline: TimelineEdits) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(AudioMatchProfiler.CacheParameters(trackID: 1, timeline: timeline))
        }
        var cut = TimelineEdits()
        let half = cut.split(at: CMTime(value: 1, timescale: 2), sourceDuration: duration)
        let second = try #require(half)
        var keys = [try key(cut)]
        // Plain cuts keep the keys they had.
        let text = try #require(String(data: keys[0], encoding: .utf8))
        #expect(!text.contains("audio") && !text.contains("transition") && !text.contains("ramp") && !text.contains("conformed"))

        for change in [TimelineTransition(incomingSectionID: second, duration: 0.2),
                       TimelineTransition(incomingSectionID: second, duration: 0.3),
                       TimelineTransition(incomingSectionID: second, duration: 0.2, audioCrossfadeDuration: 0.1),
                       TimelineTransition(incomingSectionID: second, duration: 0.2, audioSplitOffset: -0.1)] {
            var timeline = cut
            timeline.setTransition(change)
            keys.append(try key(timeline))
        }
        var silent = cut
        let normalSpeed = try #require(RationalRate(numerator: 1, denominator: 1))
        let silenced = silent.setSpeed(segmentID: second, rate: normalSpeed, audioMode: .mute, sourceDuration: duration)
        #expect(silenced)
        keys.append(try key(silent))
        #expect(Set(keys).count == keys.count)

        // TimelineTimeMap profiling caches through AnalysisCache and invalidates when edited timing changes.
        let trimA = TimelineTimeMap(
            segments: [
                TimelineSegment(
                    kind: .clip,
                    startTime: .zero,
                    endTime: CMTime(value: 4, timescale: 10),
                    sourceStartTime: CMTime(value: 2, timescale: 10),
                    sourceEndTime: CMTime(value: 6, timescale: 10)
                ),
            ],
            sourceDuration: duration
        )
        let trimB = TimelineTimeMap(
            segments: [
                TimelineSegment(
                    kind: .clip,
                    startTime: .zero,
                    endTime: CMTime(value: 4, timescale: 10),
                    sourceStartTime: .zero,
                    sourceEndTime: CMTime(value: 4, timescale: 10)
                ),
            ],
            sourceDuration: duration
        )
        let firstMap = try await AudioMatchProfiler.profile(url: source, timeMap: trimA, cache: cache)
        let cachedMap = try await AudioMatchProfiler.profile(url: source, timeMap: trimA, cache: cache)
        let changedMap = try await AudioMatchProfiler.profile(url: source, timeMap: trimB, cache: cache)
        #expect(!firstMap.cacheHit && cachedMap.cacheHit && cachedMap.profile == firstMap.profile)
        #expect(!changedMap.cacheHit && changedMap.profile != firstMap.profile)
    }
}
