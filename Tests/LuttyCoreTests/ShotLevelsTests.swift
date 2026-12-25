@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private func time(_ frame: Int64) -> CMTime { CMTime(value: frame, timescale: 48_000) }

private func shot(_ edited: Range<Int64>, source: Int64, volume: Double, mode: SegmentAudioSpeedMode = .keepPitch) -> TimelineSegment {
    TimelineSegment(kind: .clip, audioMode: mode, gainDB: volume, startTime: time(edited.lowerBound), endTime: time(edited.upperBound),
                                  sourceStartTime: time(source), sourceEndTime: time(source + Int64(edited.count)))
}

/// Takes the result of a mutating call, which `#require` can't.
private func check(_ done: Bool, sourceLocation: SourceLocation = #_sourceLocation) throws {
    try #require(done, sourceLocation: sourceLocation)
}

private func linear(_ volume: Double) -> Float { Float(pow(10, volume / 20)) }

@Test(.fastTest, .timeLimit(.minutes(1))) func shotVolumesRampAtSplitsAndStepUnderFades() {
    // A split that plays straight through, then a cut in the source, then a silent shot that keeps its own volume.
    let segments = [shot(0..<4_800, source: 0, volume: 0), shot(4_800..<9_600, source: 4_800, volume: 12),
                    shot(9_600..<14_400, source: 24_000, volume: -6), shot(14_400..<19_200, source: 28_800, volume: 9, mode: .mute)]
    let levels = ShotLevels(segments: segments)
    func played(_ gain: ShotLevelGain, blocks: [Int], change: (Int, () -> Void)? = nil) -> [Float] {
        var gain = gain
        var samples = [Float](repeating: 1, count: 19_200 * 2)
        var start = 0
        while start < 19_200 {
            for block in blocks where start < 19_200 {
                if let change, change.0 == start { change.1() }
                let count = min(block, 19_200 - start)
                gain.refresh(at: Int64(start))
                samples.withUnsafeMutableBufferPointer {
                    gain.apply(to: $0.baseAddress! + start * 2, channels: 2, frames: count, start: Int64(start))
                }
                start += count
            }
        }
        #expect((0..<19_200).allSatisfy { samples[$0 * 2] == samples[$0 * 2 + 1] })
        return (0..<19_200).map { samples[$0 * 2] }
    }
    let whole = played(ShotLevelGain(levels, rate: 48_000), blocks: [19_200])
    #expect(played(ShotLevelGain(levels, rate: 48_000), blocks: [1, 479, 1_024, 37]) == whole)
    #expect(whole[..<4_320].allSatisfy { $0 == 1 })
    #expect(whole[5_280..<9_600].allSatisfy { $0 == linear(12) })
    #expect(abs(whole[4_800] - (1 + linear(12)) / 2) < 0.01)
    let largestStep = (4_320..<5_281).map { abs(whole[$0] - whole[$0 - 1]) }.max() ?? 1
    #expect(largestStep < (linear(12) - 1) / 900)
    #expect(whole[9_600..<14_400].allSatisfy { $0 == linear(-6) } && whole[14_400...].allSatisfy { $0 == 1 })

    // With every shot that is heard at 0 dB nothing is scaled at all.
    #expect(!ShotLevels(segments: [segments[0], segments[3]]).isActive)

    // An AAC decoder's priming starts before zero, and a clip's only shot has no end.
    var primed = [Float](repeating: 1, count: 2_048)
    var single = ShotLevelGain(ShotLevels(segments: [shot(0..<4_800, source: 0, volume: 12)]), rate: 48_000)
    single.refresh(at: -1_024)
    primed.withUnsafeMutableBufferPointer { single.apply(to: $0.baseAddress!, channels: 1, frames: 2_048, start: -1_024) }
    #expect(primed.allSatisfy { $0 == linear(12) })

    // A sound that runs past its cut, in a dissolve, keeps its own shot's volume.
    let tail = played(ShotLevelGain(levels, rate: 48_000, bounds: 5_280..<9_600), blocks: [512])
    #expect(tail.allSatisfy { $0 == linear(12) })

    // A volume changed during playback moves to its new value over 10 ms, then holds it.
    let live = LiveShotLevels(.none)
    let changed = played(ShotLevelGain(.none, live: live, rate: 48_000), blocks: [512], change: (5_632, { live.update(levels) }))
    #expect(changed[..<5_632].allSatisfy { $0 == 1 })
    #expect(changed[6_112..<9_600].allSatisfy { $0 == linear(12) })
    #expect((5_632..<6_113).allSatisfy { abs(changed[$0] - changed[$0 - 1]) < (linear(12) - 1) / 400 })
}

/// What a shot with a volume is joined to.
enum ShotVolumeJoin: String, CaseIterable, Sendable { case split, cut, dissolve, early, speed, silent, replacedVoice }

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ShotVolumeMediaTests {
    /// The two tones are in phase at the cut, so what the middle of an overlap plays is known.
    @Test(arguments: ShotVolumeJoin.allCases)
    func aShotVolumeSoundsTheSameInPreviewAndExport(_ join: ShotVolumeJoin) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyShotVolume-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await makeAudioClip(in: directory, name: "tone", seconds: 2) { frame, _ in
            Float(0.1 * sin(2 * .pi * 1_000 * Double(frame) / 48_000))
        }
        // 0–0.8 s at −6 dB, then the rest at +6 dB. All but a straight split lose 0.8–1.2 s between them.
        var timeline = TimelineEdits()
        let second = timeline.split(at: 0.8, sourceDuration: 2)
        var incoming = try #require(second)
        if join != .split, join != .replacedVoice {
            let last = timeline.split(at: 1.2, sourceDuration: 2)
            try check(timeline.delete(segmentID: incoming, sourceDuration: 2))
            incoming = try #require(last)
        }
        let duration = CMTime(value: 2, timescale: 1)
        let outgoing = try #require(timeline.segments(sourceDuration: 2).first).sectionID
        try check(timeline.setShotVolume(segmentID: outgoing, gainDB: -6, sourceDuration: duration))
        try check(timeline.setShotVolume(segmentID: incoming, gainDB: 6, sourceDuration: duration))
        var edits = AudioEdits()
        switch join {
        case .split, .cut: break
        case .replacedVoice:
            // Twice as loud as the clip, and heard on both sides of the split.
            let take = try await makeAudioClip(in: directory, name: "take", seconds: 1) { frame, _ in
                Float(0.2 * sin(2 * .pi * 1_000 * Double(frame) / 48_000))
            }
            edits.setVoiceReplacement(VoiceReplacement(start: 0.6, end: 0.94, sourcePath: take.path))
        case .dissolve:
            timeline.transitions = [TimelineTransition(incomingSectionID: incoming, kind: .dissolve, duration: 0.2,
                                                       audioCrossfadeDuration: 0.2)]
        case .early:
            timeline.transitions = [TimelineTransition(incomingSectionID: incoming, duration: 0,
                                                       audioCrossfadeDuration: 0.02, audioSplitOffset: -0.2)]
        case .speed:
            let double = try #require(RationalRate(numerator: 2, denominator: 1))
            try check(timeline.setSpeed(segmentID: incoming, rate: double, audioMode: .keepPitch, sourceDuration: duration))
        case .silent:
            let unit = try #require(RationalRate(numerator: 1, denominator: 1))
            try check(timeline.setSpeed(segmentID: incoming, rate: unit, audioMode: .mute, sourceDuration: duration))
        }

        var exported = try await export(source, timeline: timeline, edits: edits, in: directory)
        var heard = try await preview(source, timeline: timeline, edits: edits)
        if join == .silent {
            // The sound may stop where the last shot that has any ends.
            try #require(min(exported.count, heard.count) >= 38_400)
            exported += [Float](repeating: 0, count: max(0, 57_600 - exported.count))
            heard += [Float](repeating: 0, count: max(0, 57_600 - heard.count))
        }
        try #require(min(exported.count, heard.count) >= 57_600)
        let difference = zip(exported, heard).map { abs($0 - $1) }.max() ?? 1
        #expect(difference < 2e-3, "\(join): preview and export differ by \(difference)")

        // The peak of each shot's tone, away from the join.
        let (quiet, loud) = (0.1 * linear(-6), join == .silent ? 0 : 0.1 * linear(6))
        #expect(abs(peak(exported[9_600..<26_400]) - quiet) < 0.002)
        #expect(abs(peak(exported[45_600..<55_200]) - loud) < 0.01, "\(join): \(peak(exported[45_600..<55_200]))")
        switch join {
        case .replacedVoice:
            // Each shot's volume applies to the new words in it.
            #expect(abs(peak(exported[30_000..<36_000]) - 2 * quiet) < 0.004)
            #expect(abs(peak(exported[40_800..<44_000]) - 2 * loud) < 0.02)
        case .dissolve:
            // Equal-power halves of each shot at its own volume, not one volume over both.
            let middle = Float(0.5.squareRoot()) * (quiet + loud)
            #expect(abs(peak(exported[38_352..<38_400]) - middle) < 0.004 && abs(peak(exported[38_400..<38_448]) - middle) < 0.004)
        case .early:
            // The second shot's sound is heard before its picture, at its own volume.
            #expect(abs(peak(exported[31_200..<36_000]) - loud) < 0.002)
        case .split:
            // No sharper than the louder tone's own slope.
            let steps: [Float] = (37_440..<39_360).map { abs(exported[$0] - exported[$0 - 1]) }
            let slope: Float = 2 * .pi * 1_000 / 48_000
            #expect((steps.max() ?? 1) < loud * slope * 1.02)
            // Halfway through the ramp at the split. The tone is at zero there, so a hard step has no sharp edge.
            #expect(abs(peak(exported[38_352..<38_448]) - (quiet + loud) / 2) < 0.01)
        default: break
        }
    }

    /// Raising a loud shot can't clip either renderer, and Normalize keeps the difference between shots.
    @Test func volumesStayUnderTheCeilingAndSurviveNormalize() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyShotVolume-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await makeAudioClip(in: directory, name: "loud", seconds: 2) { frame, _ in
            let amplitude: Double = frame < 48_000 ? 0.05 : 0.6
            return Float(amplitude * sin(2 * .pi * 1_000 * Double(frame) / 48_000))
        }
        let duration = CMTime(value: 2, timescale: 1)
        var timeline = TimelineEdits()
        let second = timeline.split(at: 1, sourceDuration: 2)
        let loud = try #require(second)
        try check(timeline.setShotVolume(segmentID: loud, gainDB: 12, sourceDuration: duration))
        for samples in [try await export(source, timeline: timeline, in: directory),
                        try await preview(source, timeline: timeline, edits: AudioEdits())] {
            let level = referenceTruePeakDB(samples, channels: 1)
            #expect(level <= AudioTruePeak.defaultCeilingDB + 0.1 && level > AudioTruePeak.defaultCeilingDB - 1.5)
        }

        // The loud shot is 21.6 dB over the other. Volumes bring them to 5.6 dB apart.
        let quiet = try #require(timeline.segments(sourceDuration: 2).first).sectionID
        try check(timeline.setShotVolume(segmentID: loud, gainDB: -10, sourceDuration: duration))
        try check(timeline.setShotVolume(segmentID: quiet, gainDB: 6, sourceDuration: duration))
        var edits = AudioEdits()
        edits.normalizeLoudness = true
        edits.loudnessTarget = .podcast
        let exported = try await export(source, timeline: timeline, edits: edits, in: directory)
        let heard = try await preview(source, timeline: timeline, edits: edits)
        for samples in [exported, heard] {
            let apart = 20 * log10(peak(samples[57_600..<86_400]) / peak(samples[9_600..<38_400]))
            #expect(abs(Double(apart) - (20 * log10(12.0) - 16)) < 0.2, "\(apart) dB apart")
            var meter = AudioLoudnessMeter(rate: 48_000, channels: 1)
            samples.withUnsafeBufferPointer { meter.append($0.baseAddress, frames: samples.count, channels: 1) }
            let loudness = try #require(meter.integratedLUFS)
            #expect(abs(loudness - AudioEdits.LoudnessTarget.podcast.lufs) < 0.3, "\(loudness) LUFS")
        }
    }

    private func peak(_ samples: ArraySlice<Float>) -> Float { samples.map(abs).max() ?? 0 }

    private func export(_ source: URL, timeline: TimelineEdits, edits: AudioEdits = AudioEdits(), in directory: URL) async throws -> [Float] {
        var grade = Grade()
        grade.timeline = timeline
        grade.audio = edits
        let output = directory.appending(path: "\(UUID()).mov")
        try await ProductionExport.run(source: source, grade: grade, destination: output, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: [:])
        let decoded = try await decodeAudio(output)
        return (0..<decoded.frames).map { decoded.samples[$0 * decoded.channels] }
    }

    /// The first channel as the player hears it, through the session the app builds.
    private func preview(_ source: URL, timeline: TimelineEdits, edits: AudioEdits) async throws -> [Float] {
        let original = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let video = try #require(try await original.loadTracks(withMediaType: .video).first)
        let duration = try await original.load(.duration)
        let segments = try await timeline.snappedSegments(sourceDuration: duration, track: video)
        let levels = ShotLevels(segments: segments)
        let transitions = timeline.resolvedTransitions(segments: segments, sourceDuration: duration)
        let asset: AVAsset
        let playable: AudioEditing.PlaybackSource
        if timeline.hasRetimeEdits {
            let carrier = try await RetimedPlaybackCarrier(source, timeline: timeline)
            (asset, playable) = (carrier.composition, carrier.playbackSource)
        } else {
            asset = try await timeline.asset(from: original)
            playable = AudioEditing.PlaybackSource(asset)
        }
        let analysis = try await AudioEditing.measureLoudness(for: playable, edits: edits, levels: levels, transitions: transitions)
        let playback = try #require(try await AudioEditing.playbackSession(
            for: playable, edits: edits, levels: levels, analysis: analysis, waitsForRenderer: true, transitions: transitions))
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: AudioEditing.floatPCM)
        output.audioMix = playback.mix
        reader.add(output)
        try #require(reader.startReading())
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            try sample.withAudioBufferList { buffers, _ in
                let buffer = try #require(buffers.first)
                let data = try #require(buffer.mData?.assumingMemoryBound(to: Float.self))
                samples += (0..<sample.numSamples).map { data[$0 * Int(buffer.mNumberChannels)] }
            }
        }
        if let error = reader.error { throw error }
        #expect(playback.session.issue == nil)
        return samples
    }
}
