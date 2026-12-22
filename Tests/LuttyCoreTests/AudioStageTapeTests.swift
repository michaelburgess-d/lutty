import AVFoundation
import Foundation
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
        func retimed(_ voices: [RetimedAudioPlan.Voice]?) -> AudioStageTape.Key {
            AudioStageTape.Key(track: track, edit: .retimed(sampleRate: 48_000, totalFrames: 0, runs: [], voices: voices),
                               edits: AudioEdits(), delivery: Self.delivery(channels: 2, rate: 48_000))
        }
        #expect(retimed(nil) == retimed(nil))
        #expect(retimed(nil) != retimed([]))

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

    @Test(.fastTest, .timeLimit(.minutes(1))) func audioThatDoesNotFitIsDecodedEveryTime() throws {
        let track = try Self.track()
        let key = AudioStageTape.Key(track: track, edit: .track(range: nil, boundaries: .empty), edits: AudioEdits(),
                                     delivery: Self.delivery(channels: 2), engines: .basic)
        let expected = try Self.render(Pass(), channels: 2, key: nil, tapes: nil, engines: .basic)
        let small = AudioStageTapes(byteLimit: 8_000)
        for _ in 0..<2 {
            let pass = try Self.render(Pass(), channels: 2, key: key, tapes: small, engines: .basic)
            #expect(!pass.replayed)
            #expect(pass.blocks == expected.blocks)
        }
        #expect(small.tape(for: key) == nil)
        #expect(small.recorder(for: key) == nil)

        // A pass that stops early leaves no tape and gives its bytes back.
        let whole = AudioStageTapes(byteLimit: 200_000)
        for _ in 0..<8 {
            _ = try Self.render(Pass(), channels: 2, key: key, tapes: whole, engines: .basic, finishes: false)
            #expect(whole.tape(for: key) == nil)
        }
        #expect(try !Self.render(Pass(), channels: 2, key: key, tapes: whole, engines: .basic).replayed)
        #expect(try Self.render(Pass(), channels: 2, key: key, tapes: whole, engines: .basic).blocks == expected.blocks)
        #expect(whole.tape(for: key) != nil)
    }

    @Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func loudnessIsTheSameWithAndWithoutTapes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-tape-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var noise = TestNoise(seed: 19)
        let clip = try await makeAudioClip(in: folder, name: "tape", channels: 2, seconds: 1.2) { frame, _ in
            Float(noise.next() * (frame % 9_000 < 3_000 ? 0.7 : 0.05))
        }
        let asset = AVURLAsset(url: clip)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        for noiseReduction in [0, 0.5] {
            var edits = AudioEdits()
            edits.normalizeLoudness = true
            edits.noiseReduction = noiseReduction
            var results: [(gain: Double, lufs: Double?)] = []
            // Nothing fits in the first store, so each of its passes decodes the track.
            for tapes in [AudioStageTapes(byteLimit: 0), AudioStageTapes()] {
                let delivery = Self.delivery(channels: 2)
                let gain = try await AudioEditing.gain(for: track, asset: asset, edits: edits, analysis: nil,
                                                       delivery: delivery, boundaries: .empty, tapes: tapes)
                let lufs = try await AudioEditing.deliveredLoudnessLUFS(
                    of: track, asset: asset, edits: edits, gain: gain, delivery: delivery, boundaries: .empty, tapes: tapes)
                results.append((gain, lufs))
            }
            #expect(results[0].gain == results[1].gain)
            #expect(results[0].lufs == results[1].lufs)
            #expect(results[0].lufs != nil)
        }
    }
}
