import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyAudio
@testable import LuttyCore

/// Replaying a recorded track against decoding and denoising it again, bit for bit.
struct AudioStageTapeTests {
    private struct Block: Equatable {
        let start: Int64
        let samples: [UInt32]
    }

    private struct Pass {
        var edits = AudioEdits()
        var gain = 1.0
        var ceilingDB = -1.0
        var limits = true
    }

    /// Decoded buffers with a short hole, an overlap and a hole long enough to start a new run.
    private static let buffers: [(start: Int64, frames: Int)] = [
        (240, 1_100), (1_340, 700), (3_000, 500), (3_300, 600), (120_000, 900),
    ]

    private static func delivery(channels: Int, rate: Double = 48_000) -> AudioDeliveryFormat {
        AudioDeliveryFormat(sampleRate: rate, sourceChannels: channels, outputChannels: min(2, channels), ceilingDB: -1,
                            sourceLayout: channels == 6 ? taggedLayoutData(kAudioChannelLayoutTag_MPEG_5_1_A) : nil, aac: nil)
    }

    private static func track() throws -> AVAssetTrack {
        try #require(AVMutableComposition().addMutableTrack(withMediaType: .audio,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid))
    }

    /// Renders one pass the way an export does, taping it when `records` and replaying when the tapes hold the track.
    private static func render(_ pass: Pass, channels: Int, key: AudioStageTape.Key?, tapes: AudioStageTapes?,
                               engines: AudioProcessor.Engines, records: Bool = true, finishes: Bool = true)
        throws -> (blocks: [Block], replayed: Bool) {
        var delivery = Self.delivery(channels: channels)
        delivery.limiterCeilingDB = pass.ceilingDB
        let renderer = try AudioEditing.passRenderer(
            edits: pass.edits, gain: pass.gain, delivery: delivery,
            channelLabels: AudioChannelLayoutLabels.labels(in: delivery.sourceLayout, channelCount: channels),
            limits: pass.limits, engines: engines, key: key, tapes: tapes, records: records)
        var blocks: [Block] = []
        let sink: AudioExportRenderer.Sink = { samples, start in
            blocks.append(Block(start: start, samples: samples.map(\.bitPattern)))
        }
        if renderer.isReplaying {
            while try renderer.replayNext(into: sink) {}
            return (blocks, true)
        }
        var noise = TestNoise(seed: 7)
        for buffer in buffers {
            let samples = (0..<buffer.frames * channels).map { _ in Float(noise.next() * 0.6) }
            try samples.withUnsafeBufferPointer { try renderer.render($0, at: buffer.start, into: sink) }
        }
        if finishes {
            try renderer.finish(into: sink)
            renderer.commitRecording()
        }
        return (blocks, false)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)), arguments: [1, 2, 6], [0.0, 0.6])
    func laterPassesMatchDecodingAgain(channels: Int, noiseReduction: Double) throws {
        let track = try Self.track()
        for engines in [AudioProcessor.Engines.automatic, .basic] {
            var source = AudioEdits()
            source.noiseReduction = noiseReduction
            var shaped = source
            shaped.gainDB = 4
            shaped.bassDB = 5
            shaped.highPassHz = 90
            // The first pass is unlimited, as the loudness measurement's is, and ends its runs sooner than the others.
            let passes = [
                Pass(edits: source, limits: false), Pass(edits: source, gain: 3), Pass(edits: source, gain: 0.7, ceilingDB: -6),
                Pass(edits: shaped, gain: 1.4, ceilingDB: -2), Pass(edits: source, limits: false),
            ]
            let tapes = AudioStageTapes()
            for (index, pass) in passes.enumerated() {
                let key = AudioStageTape.Key(track: track, edit: .track(range: nil, boundaries: .empty), edits: pass.edits,
                                             delivery: Self.delivery(channels: channels), engines: engines)
                let expected = try Self.render(pass, channels: channels, key: nil, tapes: nil, engines: engines)
                let actual = try Self.render(pass, channels: channels, key: key, tapes: tapes, engines: engines)
                #expect(actual.replayed == (index > 0))
                #expect(!expected.blocks.isEmpty)
                #expect(actual.blocks == expected.blocks, "pass \(index)")
            }
        }
    }

    @Test(.fastTest, .timeLimit(.minutes(1))) func keysCoverWhatTheTapeHolds() throws {
        let track = try Self.track()
        let other = try Self.track()
        func key(_ track: AVAssetTrack, range: CMTimeRange? = nil, boundaries: AudioEditing.BoundaryPlan = .empty,
                 edits: AudioEdits = AudioEdits(), rate: Double = 48_000, channels: Int = 2) -> AudioStageTape.Key {
            AudioStageTape.Key(track: track, edit: .track(range: range, boundaries: boundaries), edits: edits,
                               delivery: Self.delivery(channels: channels, rate: rate))
        }
        let base = key(track)
        #expect(base == key(track))
        #expect(base != key(other))
        #expect(base != key(track, range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 2))))
        var fades = AudioEditing.BoundaryPlan.empty
        fades.sampleRate = 44_100
        #expect(base != key(track, boundaries: fades))
        #expect(base != key(track, rate: 44_100))
        #expect(base != key(track, channels: 1))

        // A retimed clip's runs stay the same when a transition makes its shots overlap.
        func retimed(_ voices: [RetimedAudioPlan.Voice]?, levels: ShotLevels = .none) -> AudioStageTape.Key {
            AudioStageTape.Key(track: track, edit: .retimed(sampleRate: 48_000, totalFrames: 0, runs: [], voices: voices,
                                                            levels: levels),
                               edits: AudioEdits(), delivery: Self.delivery(channels: 2, rate: 48_000))
        }
        #expect(retimed(nil) == retimed(nil))
        #expect(retimed(nil) != retimed([]))
        // A shot's volume changes the sound, never the runs.
        let louder = ShotLevels(segments: [TimelineSegment(kind: .clip, gainDB: 6, startTime: .zero, endTime: CMTime(value: 1, timescale: 1),
                                                           sourceStartTime: .zero, sourceEndTime: CMTime(value: 1, timescale: 1))])
        #expect(retimed(nil) != retimed(nil, levels: louder))

        // Settings after the taped stages share a tape. The denoiser's own setting does not.
        var later = AudioEdits()
        later.gainDB = 6
        later.trebleDB = -4
        #expect(base == key(track, edits: later))
        var denoised = AudioEdits()
        denoised.noiseReduction = 0.4
        var stronger = denoised
        stronger.noiseReduction = 0.8
        let usesModel = AudioProcessor.Engines.automatic.topology(for: denoised, channels: 2).neuralDenoise
        #expect((base != key(track, edits: denoised)) == usesModel)
        #expect((key(track, edits: denoised) != key(track, edits: stronger)) == usesModel)
    }
}
