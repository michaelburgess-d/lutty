@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyComposite
@testable import LuttyCore

/// The Composite export once dropped the sound a transition brings in, and its preview couldn't play it.
@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct CompositeTransitionSoundMediaTests {
    @Test func previewAndExportPlayTheSoundATransitionBringsIn() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyCompositeTransition-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Only the part cut out is loud. The second shot's sound starts 0.1 s early, inside it.
        let source = try await makeAudioClip(in: directory, name: "source", seconds: 1) { frame, _ in
            Float(((19_200..<28_800).contains(frame) ? 0.5 : 0.05) * sin(2 * .pi * 440 * Double(frame) / 48_000))
        }
        let sourceDuration = CMTime(value: 1, timescale: 1)
        var timeline = TimelineEdits()
        let split = timeline.split(at: 0.4, sourceDuration: 1)
        let removed = try #require(split)
        _ = timeline.split(at: 0.6, sourceDuration: 1)
        let deleted = timeline.delete(segmentID: removed, sourceDuration: 1)
        #expect(deleted)
        let plain = timeline.timeMap(sourceDuration: sourceDuration)
        let incoming = try #require(timeline.segments(sourceDuration: 1).last)
        timeline.transitions = [TimelineTransition(
            incomingSectionID: incoming.sectionID, duration: 0, audioCrossfadeDuration: 0.02, audioSplitOffset: -0.1)]
        let timeMap = timeline.timeMap(sourceDuration: sourceDuration)
        try #require(timeMap.transitions.count == 1)
        #expect(timeMap != plain, "A changed transition must make the preview's sound again")

        let exported = try await exportedSound(source, timeMap: timeMap)
        let withoutTransition = try await exportedSound(source, timeMap: plain)
        let sound = try #require(try await CompositeEditedSound.load(
            url: source, timeMap: timeMap, audioEdits: AudioEdits(), waitsForRenderer: true))
        let heard = try await previewedSound(sound, frames: 38_400)

        // 0.32 s to 0.38 s, before the cut: the second shot's loud lead-in, or the first shot's quiet end.
        let leadIn = 15_360..<18_240
        #expect(level(exported[leadIn]) > 0.3)
        #expect(level(withoutTransition[leadIn]) < 0.05)
        for start in stride(from: 0, to: 38_400, by: 2_400) {
            let window = start..<(start + 2_400)
            let (preview, export) = (level(heard[window]), level(exported[window]))
            #expect(abs(preview - export) < 0.02, "At frame \(start) the preview is \(preview) and the export \(export)")
        }
        #expect(sound.session.issue == nil)

        // A volume on a shot, with nothing cut, is heard in both too.
        var volumes = Grade()
        let second = volumes.timeline.split(at: 0.8, sourceDuration: 1)
        let tail = try #require(second)
        let set = volumes.timeline.setShotVolume(segmentID: tail, gainDB: 12, sourceDuration: sourceDuration)
        #expect(set)
        let map = try #require(CompositeSourceEditOverrides.from(grade: volumes, sourceDuration: sourceDuration).timeMap)
        #expect(CompositeEditedSound.isNeeded(for: map), "The preview must not play the picture's own sound")
        let raised = try await exportedSound(source, timeMap: map)
        let raisedSound = try #require(try await CompositeEditedSound.load(
            url: source, timeMap: map, audioEdits: AudioEdits(), waitsForRenderer: true))
        for samples in [raised, try await previewedSound(raisedSound, frames: 48_000)] {
            let change = level(samples[40_800..<45_600]) / level(samples[31_200..<36_000])
            #expect(abs(change - pow(10, 12.0 / 20)) < 0.05, "The volume changed the sound by \(change)")
        }

        // A muted source makes no sound to preview.
        var muted = AudioEdits()
        muted.muted = true
        let silenced = try await CompositeEditedSound.load(url: source, timeMap: timeMap, audioEdits: muted)
        #expect(silenced == nil)
    }

    private func level(_ samples: ArraySlice<Float>) -> Double {
        (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count))).squareRoot()
    }

    private func exportedSound(_ url: URL, timeMap: TimelineTimeMap) async throws -> [Float] {
        let mixer = try await CompositionAudioMixer.open(
            voices: [CompositionAudioVoice(id: "voice", url: url, timeMap: timeMap)], duration: timeMap.editedDuration)
        defer { mixer.close() }
        var left: [Float] = []
        while let chunk = try mixer.nextPCMChunk(maxFrames: 4_096) {
            let channels = try #require(chunk.floatChannelData)
            left.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: Int(chunk.frameLength)))
        }
        try #require(left.count >= 38_400)
        return left
    }

    private func previewedSound(_ sound: CompositeEditedSound, frames: Int) async throws -> [Float] {
        let track = try #require(try await sound.composition.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: sound.composition)
        defer { if reader.status == .reading { reader.cancelReading() } }
        var settings = AudioEditing.floatPCM
        settings[AVSampleRateKey] = 48_000
        settings[AVNumberOfChannelsKey] = 1
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        output.audioMix = sound.mix
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(value: Int64(frames), timescale: 48_000))
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            try sample.withAudioBufferList { buffers, _ in
                let data = try #require(buffers.first?.mData).assumingMemoryBound(to: Float.self)
                samples.append(contentsOf: UnsafeBufferPointer(start: data, count: sample.numSamples))
            }
        }
        if let error = reader.error { throw error }
        try #require(samples.count >= frames)
        return samples
    }
}
