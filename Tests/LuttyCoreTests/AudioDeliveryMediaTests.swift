import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private func scratchDirectory(_ name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private func tone(_ frame: Int, amplitude: Double, rate: Double = 48_000, frequency: Double = 997) -> Float {
    Float(amplitude * sin(2 * .pi * frequency * Double(frame) / rate))
}

private func export(_ source: URL, grade: Grade, to destination: URL, preset: String,
                    settings: [String: String] = [:]) async throws {
    try await ProductionExport.run(source: source, grade: grade, destination: destination, preset: preset,
                                   aspect: "keep", includeLocation: false, settings: settings)
}

/// The first channel of `asset` as a player hears it through `mix`.
private func playThrough(_ mix: AVAudioMix, of asset: AVAsset) async throws -> [Float] {
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let reader = try AVAssetReader(asset: asset)
    let mixed = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: AudioEditing.floatPCM)
    mixed.audioMix = mix
    reader.add(mixed)
    try #require(reader.startReading())
    var played: [Float] = []
    while let sample = mixed.copyNextSampleBuffer() {
        try sample.withAudioBufferList { buffers, _ in
            let first = try #require(buffers.first)
            let data = try #require(first.mData?.assumingMemoryBound(to: Float.self))
            let channels = Int(first.mNumberChannels)
            played += (0..<sample.numSamples).map { data[$0 * channels] }
        }
    }
    if let error = reader.error { throw error }
    return played
}

// MARK: - Early and late audio at a cut

/// Normalize measures loudness before the export mixes anything. It once left behind a fade plan with
/// no transitions, so sound that should start before the picture cut started on it instead.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: [false, true])
func exportsKeepEarlyAudioWithAndWithoutNormalize(normalize: Bool) async throws {
    let directory = try scratchDirectory("LuttySplit")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "split", seconds: 2) { frame, _ in
        tone(frame, amplitude: 0.3, frequency: frame < 33_600 ? 440 : 880)
    }
    // Cut 0.6–1.0 s out. The second shot's sound starts 0.2 s before its picture.
    var grade = Grade()
    let middle = grade.timeline.split(at: 0.6, sourceDuration: 2)
    let removed = try #require(middle)
    _ = grade.timeline.split(at: 1.0, sourceDuration: 2)
    try #require(grade.timeline.delete(segmentID: removed, sourceDuration: 2) == true)
    let incoming = try #require(grade.timeline.segments(sourceDuration: 2).last)
    grade.timeline.transitions = [TimelineTransition(
        incomingSectionID: incoming.sectionID, duration: 0, audioCrossfadeDuration: 0.02, audioSplitOffset: -0.2)]
    grade.audio.normalizeLoudness = normalize

    let output = directory.appending(path: "split-export.mov")
    try await export(source, grade: grade, to: output, preset: "high-def-video", settings: [:])
    let decoded = try await decodeAudio(output)
    let window = (22_080..<25_920).map { decoded.samples[$0 * decoded.channels] }
    let crossings = zip(window, window.dropFirst()).count { ($0 < 0) != ($1 < 0) }
    let frequency = Double(crossings) / 2 / 0.08
    #expect(abs(frequency - 880) < 30, "heard \(frequency) Hz just before the cut")
}

/// Measuring loudness had no limit of its own, so a read that never returned left the app's export waiting for ever.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: [false, true])
func anExportStopsWhenItsLoudnessMeasurementStalls(retimed: Bool) async throws {
    let directory = try scratchDirectory("LuttyStall")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "stall", seconds: 2) { frame, _ in tone(frame, amplitude: 0.3) }
    var grade = Grade()
    grade.audio.normalizeLoudness = true
    if retimed {
        let shot = try #require(grade.timeline.segments(sourceDuration: 2).first).id
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let slowed = grade.timeline.setSpeed(segmentID: shot, rate: half, audioMode: .varispeed,
                                             slowMotionMethod: .nearest, sourceDuration: CMTime(value: 2, timescale: 1))
        try #require(slowed)
    }
    let output = directory.appending(path: "stalled.mov")
    let error = await #expect(throws: LuttyError.self) {
        _ = try await ProductionExport.runVerified(
            source: source, grade: grade, destination: output, preset: "high-def-video", aspect: "keep",
            includeLocation: false, settings: [:], stallTimeout: .nanoseconds(1))
    }
    let message = error?.localizedDescription ?? ""
    #expect(message.contains("measuring loudness") || message.contains("preparing audio"), "\(message)")
    #expect(!FileManager.default.fileExists(atPath: output.path))
}

/// The preview once measured loudness as if every cut were plain, and so played at another level than the export.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func loudnessCountsTheSoundTransitionsBringIn() async throws {
    let directory = try scratchDirectory("LuttyTransitionLoudness")
    defer { try? FileManager.default.removeItem(at: directory) }
    // Only the part cut out is loud. The second shot's sound starts 0.2 s early, inside it.
    let source = try await makeAudioClip(in: directory, name: "loudness", seconds: 2) { frame, _ in
        tone(frame, amplitude: (28_800..<48_000).contains(frame) ? 0.6 : 0.05)
    }
    var timeline = TimelineEdits()
    let middle = timeline.split(at: 0.6, sourceDuration: 2)
    let removed = try #require(middle)
    _ = timeline.split(at: 1.0, sourceDuration: 2)
    try #require(timeline.delete(segmentID: removed, sourceDuration: 2) == true)
    let incoming = try #require(timeline.segments(sourceDuration: 2).last)
    timeline.transitions = [TimelineTransition(
        incomingSectionID: incoming.sectionID, duration: 0, audioCrossfadeDuration: 0.02, audioSplitOffset: -0.2)]
    let transitions = timeline.resolvedTransitions(sourceDuration: 2)
    try #require(transitions.count == 1)
    var edits = AudioEdits()
    edits.normalizeLoudness = true

    let asset = try await timeline.asset(from: source)
    let plain = try #require(try await AudioEditing.measureLoudness(for: asset, edits: edits))
    let heard = try #require(try await AudioEditing.measureLoudness(for: asset, edits: edits, transitions: transitions))
    let heardGain = try #require(heard.gainDB)
    let plainGain = try #require(plain.gainDB)
    #expect(heardGain < plainGain - 1)
    #expect(heard.matches(asset, edits: edits, transitions: transitions))
    #expect(!heard.matches(asset, edits: edits))
    #expect(!plain.matches(asset, edits: edits, transitions: transitions))
}

// MARK: - Crossfade crest and neutral transcodes

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(2))) func crossfadedJoinsAndNeutralTranscodesStayUnderTheCeiling() async throws {
    let directory = try scratchDirectory("LuttyCrest")
    defer { try? FileManager.default.removeItem(at: directory) }
    // A 250 Hz tone at 0.9: cutting a whole number of cycles leaves both crossfade legs in phase,
    // so the equal-power overlap peaks near 0.9 × √2 ≈ 1.27 with neutral edits.
    let source = try await makeAudioClip(in: directory, name: "periodic", seconds: 2) { frame, _ in
        tone(frame, amplitude: 0.9, frequency: 250)
    }
    var cuts = TimelineEdits()
    cuts.rippleDelete = true
    let middle = cuts.split(at: 0.6, sourceDuration: 2)
    let removed = try #require(middle)
    _ = cuts.split(at: 1.0, sourceDuration: 2)
    try #require(cuts.delete(segmentID: removed, sourceDuration: 2) == true)
    var grade = Grade()
    grade.timeline = cuts
    let asset = try await cuts.asset(from: source)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    #expect(try await AudioEditing.boundaryPlan(for: track, transitions: [], levels: .none).crossfades.count == 1)

    // PCM master and low-rate AAC (−2 dBTP), Normalize off.
    for (preset, settings, ceiling) in [("high-def-video", [String: String](), -1.0),
                                        ("custom", ["format": "mp4", "codec": "h264", "audioMode": "stereo",
                                                    "audioKbps": "96"], -2.0)] {
        let output = directory.appending(path: "crest-\(preset).\(preset == "custom" ? "mp4" : "mov")")
        try await export(source, grade: grade, to: output, preset: preset, settings: settings)
        let decoded = try await decodeAudio(output)
        let peak = referenceTruePeakDB(decoded.samples, channels: decoded.channels)
        #expect(peak <= ceiling + 0.1, "\(preset) crossfade reached \(peak) dBTP")
        #expect(peak > ceiling - 1.5, "\(preset) crossfade was over-attenuated to \(peak) dBTP")
    }

    // Preview engages the limiter at the crossfade too.
    let mix = try #require(try await AudioEditing.playbackMix(for: asset, edits: AudioEdits()))
    let preview = try await playThrough(mix, of: asset)
    #expect(referenceTruePeakDB(preview, channels: 1) <= AudioTruePeak.defaultCeilingDB + 0.1)

    // A neutral, uncut AAC transcode of material with inter-sample peaks also runs the limiter.
    let hot = try await makeAudioClip(in: directory, name: "hot", seconds: 1) { frame, _ in
        Float(0.99 * sin(2 * .pi * 12_000 * Double(frame) / 48_000 + .pi / 4))
    }
    let transcode = directory.appending(path: "transcode.mp4")
    try await export(hot, grade: Grade(), to: transcode, preset: "custom",
                     settings: ["format": "mp4", "codec": "h264", "audioKbps": "160"])
    let decoded = try await decodeAudio(transcode)
    #expect(decoded.formatID == kAudioFormatMPEG4AAC)
    let transcodePeak = referenceTruePeakDB(decoded.samples, channels: decoded.channels)
    #expect(transcodePeak <= AudioTruePeak.defaultCeilingDB + 0.1, "neutral transcode reached \(transcodePeak) dBTP")

    // Written as PCM the same sound keeps its level, because no codec can push it over.
    let master = directory.appending(path: "master.mov")
    try await export(hot, grade: Grade(), to: master, preset: "high-def-video")
    let kept = try await decodeAudio(master)
    #expect(kept.formatID == kAudioFormatLinearPCM)
    #expect(abs((kept.samples.map(abs).max() ?? 0) - 0.99 * Float(0.5.squareRoot())) < 0.001)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func joinsOverlapAndGapsFadeWithoutClicks() async throws {
    let directory = try scratchDirectory("LuttyClicks")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "tone", seconds: 1.5) { frame, _ in
        tone(frame, amplitude: 0.125, frequency: 440)
    }
    // The largest step between two samples of the tone itself.
    let toneStep = Float(0.125 * 2 * .pi * 440 / 48_000)
    /// Removes 0.6–1.073 s, which leaves the tone out of phase, and exports what is left.
    func removeMiddle(ripple: Bool) async throws -> (track: AVCompositionTrack, samples: [Float]) {
        var grade = Grade()
        grade.timeline.rippleDelete = ripple
        let middle = grade.timeline.split(at: 0.6, sourceDuration: 1.5)
        let last = grade.timeline.split(at: 1.073, sourceDuration: 1.5)
        try #require(last != nil)
        let removed = grade.timeline.delete(segmentID: try #require(middle), sourceDuration: 1.5)
        try #require(removed)
        let asset = try await grade.timeline.asset(from: source)
        // Even with no adjustments the preview needs a mix, to smooth the cut.
        #expect(try await AudioEditing.playbackMix(for: asset, edits: AudioEdits()) != nil)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first as? AVCompositionTrack)
        let output = directory.appending(path: "ripple-\(ripple).mov")
        try await export(source, grade: grade, to: output, preset: "high-def-video")
        return (track, try await decodeAudio(output).samples)
    }
    func edge(_ time: CMTime, in samples: [Float]) throws -> (step: Float, peak: Float) {
        let frame = Int((time.seconds * 48_000).rounded())
        try #require(frame > 960 && frame + 960 < samples.count)
        return (((frame - 960)..<(frame + 960)).map { abs(samples[$0] - samples[$0 - 1]) }.max() ?? 1,
                samples[(frame - 12)...(frame + 12)].map(abs).max() ?? 0)
    }

    // The source has sound on both sides of the cut, so the join overlaps instead of dipping.
    let joined = try await removeMiddle(ripple: true)
    let join = try #require(AudioEditing.boundaryFades(for: joined.track).first?.timeRange.end)
    let plan = try await AudioEditing.boundaryPlan(for: joined.track, transitions: [], levels: .none)
    let crossfade = try #require(plan.crossfades.first)
    #expect(plan.crossfades.count == 1 && crossfade.join == join)
    #expect(!plan.fades.contains { $0.timeRange.end == join || $0.timeRange.start == join })
    #expect(plan.fallbackFades.contains { $0.timeRange.end == join })
    // Two equal-power sides of one tone add up to at most √2 of its slope.
    let overlap = try edge(join, in: joined.samples)
    #expect(overlap.step < toneStep * 1.5 && overlap.peak > 0.03, "stepped \(overlap.step), peak \(overlap.peak)")
    // The incoming side is the source just before the second shot.
    let shots = joined.track.segments.filter { !$0.isEmpty }
    let incomingStart = try #require(shots.dropFirst().first).timeMapping.source.start.seconds
    for index in [0, crossfade.halfFrames / 2, crossfade.halfFrames - 1] {
        let time = incomingStart - Double(crossfade.halfFrames - index) / 48_000
        // The cut can fall between samples, so allow half a sample of the tone's slope.
        #expect(abs(crossfade.incoming[index] - Float(0.125 * sin(2 * .pi * 440 * time))) < 0.005)
    }

    // A gap fades out to silence and back in.
    let gapped = try await removeMiddle(ripple: false)
    let fades = AudioEditing.boundaryFades(for: gapped.track)
    let gapStart = try #require(fades.first?.timeRange.end)
    let gapEnd = try #require(fades.first(where: \.isFadeIn)?.timeRange.start)
    try #require(gapEnd > gapStart)
    for time in [gapStart, gapEnd] {
        let faded = try edge(time, in: gapped.samples)
        #expect(faded.step < toneStep * 1.25 && faded.peak < 0.007, "stepped \(faded.step), peak \(faded.peak)")
    }
    let (from, to) = (Int(gapStart.seconds * 48_000), Int(gapEnd.seconds * 48_000))
    #expect(gapped.samples[(from + 1)..<(to - 1)].allSatisfy { abs($0) < 0.00001 })
    #expect((gapped.samples[(from - 960)..<from].map(abs).max() ?? 0) > 0.1)
    #expect((gapped.samples[to..<(to + 960)].map(abs).max() ?? 0) > 0.1)
}

// MARK: - Normalization in the delivered layout and rate

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(2))) func normalizationMeasuresTheDeliveredLayoutAndRate() async throws {
    let directory = try scratchDirectory("LuttyLayout")
    defer { try? FileManager.default.removeItem(at: directory) }
    var grade = Grade()
    grade.audio.normalizeLoudness = true
    grade.audio.loudnessTarget = .podcast
    let steady = 9_600..<38_400

    // Identical stereo channels folded to mono: the mono file itself must read −16 LUFS, not −19.
    let stereo = try await makeAudioClip(in: directory, name: "correlated", channels: 2, seconds: 1) { frame, _ in
        tone(frame, amplitude: 0.05)
    }
    let mono = directory.appending(path: "mono.mov")
    try await export(stereo, grade: grade, to: mono, preset: "high-def-video", settings: ["audioMode": "mono"])
    let folded = try await decodeAudio(mono)
    #expect(folded.channels == 1 && folded.rate == 48_000)
    let monoLUFS = referenceToneLUFS(folded, weights: [1], frames: steady)
    #expect(abs(monoLUFS + 16) < 0.2, "mono delivery read \(monoLUFS) LUFS")

    // A 5.1 centre-only voice folded to stereo AAC.
    let surround = try await makeAudioClip(in: directory, name: "centre", channels: 6,
                                           layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A, seconds: 1) { frame, channel in
        channel == 2 ? tone(frame, amplitude: 0.05) : 0
    }
    let stereoOut = directory.appending(path: "centre.mp4")
    try await export(surround, grade: grade, to: stereoOut, preset: "custom",
                     settings: ["format": "mp4", "codec": "h264", "audioMode": "stereo", "audioKbps": "160"])
    let centre = try await decodeAudio(stereoOut)
    #expect(centre.channels == 2 && centre.storedChannels == 2 && centre.formatID == kAudioFormatMPEG4AAC)
    let centreLUFS = referenceToneLUFS(centre, weights: [1, 1], frames: steady)
    #expect(abs(centreLUFS + 16) < 0.3, "5.1 centre to stereo read \(centreLUFS) LUFS")

    // A 96 kHz mono source delivered as 48 kHz stereo AAC: an explicit upmix and a rate change.
    let high = try await makeAudioClip(in: directory, name: "high", rate: 96_000, seconds: 1) { frame, _ in
        tone(frame, amplitude: 0.05, rate: 96_000)
    }
    let upmixed = directory.appending(path: "upmixed.mp4")
    try await export(high, grade: grade, to: upmixed, preset: "custom",
                     settings: ["format": "mp4", "codec": "h264", "audioMode": "stereo", "audioKbps": "160"])
    let wide = try await decodeAudio(upmixed)
    #expect(wide.storedRate == 48_000 && wide.storedChannels == 2, "delivered \(wide.storedRate) Hz × \(wide.storedChannels)")
    #expect(zip(wide.channel(0)[steady], wide.channel(1)[steady]).allSatisfy { abs($0 - $1) < 0.002 })
    let wideLUFS = referenceToneLUFS(wide, weights: [1, 1], frames: steady)
    #expect(abs(wideLUFS + 16) < 0.3, "upmixed delivery read \(wideLUFS) LUFS")

    // 150 ms is shorter than one gating block, so frames the chain adds would dilute the measurement.
    let short = try await makeAudioClip(in: directory, name: "short", seconds: 0.15) { frame, _ in tone(frame, amplitude: 0.02) }
    let shortOut = directory.appending(path: "short-export.mov")
    try await export(short, grade: grade, to: shortOut, preset: "high-def-video")
    let brief = try await decodeAudio(shortOut)
    #expect(abs(brief.frames - 7_200) <= 1, "exported \(brief.frames) of 7200 frames")
    let briefLUFS = referenceToneLUFS(brief, weights: [1], frames: 0..<7_200)
    #expect(abs(briefLUFS + 16) < 0.15, "150 ms clip landed at \(briefLUFS) LUFS")
}

/// The edits are part of what is measured, so bass or noise reduction must not move the result off its target.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func normalizationReachesTheChosenTargetAfterTheOtherEdits() async throws {
    let directory = try scratchDirectory("LuttyTargets")
    defer { try? FileManager.default.removeItem(at: directory) }
    // A quiet bed with one clap, which sets the peaks but not the gated loudness.
    let clap = 48_000..<48_120
    var noise = TestNoise(seed: 0x1234_5678_9ABC_DEF0)
    var bed = 0.0
    let source = try await makeAudioClip(in: directory, name: "bed-with-clap", seconds: 2) { frame, _ in
        bed = 0.9 * bed + 0.1 * noise.next()
        return Float(clap.contains(frame) ? 0.79 * noise.next() : 0.09 * bed)
    }
    var normalized = AudioEdits()
    normalized.normalizeLoudness = true
    func adding(_ change: (inout AudioEdits) -> Void) -> AudioEdits {
        var edits = normalized
        change(&edits)
        return edits
    }

    // The preset picks the target unless one was chosen. Edits saved before there was a choice meant podcast.
    let saved = try JSONDecoder().decode(AudioEdits.self, from: Data(#"{"normalizeLoudness":true}"#.utf8))
    let targets: [(edits: AudioEdits, preset: String, target: AudioEdits.LoudnessTarget?)] = [
        (normalized, "youtube-1080p", .social), (normalized, "whatsapp", .social), (normalized, "custom", .podcast),
        (adding { $0.loudnessTarget = .podcast }, "youtube-1080p", .podcast),
        (adding { $0.loudnessTarget = .broadcast }, "whatsapp", .broadcast),
        (AudioEdits(), "youtube-1080p", nil), (saved, "youtube-1080p", .podcast),
    ]
    for item in targets {
        var grade = Grade()
        grade.audio = item.edits
        let plan = try await ProductionExport.plan(source: source, grade: grade, destination: directory.appending(path: "plan.mp4"),
                                                   preset: item.preset, aspect: "keep")
        #expect(plan.loudnessTarget == item.target, "\(item.preset)")
        let decoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONEncoder().encode(plan))
        #expect(decoded.loudnessTarget == item.target)
    }

    let asset = AVURLAsset(url: source)
    // The basic engines, so this does not depend on the noise model.
    func measure(_ edits: AudioEdits) async throws -> AudioEditing.LoudnessAnalysis {
        try #require(try await AudioEditing.measureLoudness(for: asset, edits: edits, ceilingDB: AudioTruePeak.defaultCeilingDB,
                                                            engines: .basic))
    }
    let baseline = try await measure(normalized)
    let baselineLUFS = try #require(baseline.integratedLUFS)
    #expect(baselineLUFS < -28)
    let bass = adding { $0.bassDB = 10; $0.lowMidDB = 8 }
    let bassLUFS = try #require(try await measure(bass).integratedLUFS)
    #expect(abs(bassLUFS - baselineLUFS) > 1)
    let cleaned = adding { $0.noiseReduction = 1 }
    #expect(!baseline.matches(asset, edits: bass) && !baseline.matches(asset, edits: cleaned))

    for (name, edits, lufs) in [("plain", normalized, -16.0), ("bass", bass, -16), ("noise reduction", cleaned, -16),
                                ("social", adding { $0.loudnessTarget = .social }, -14),
                                ("broadcast", adding { $0.loudnessTarget = .broadcast }, AudioEdits.LoudnessTarget.broadcast.lufs)] {
        let mix = try #require(try await AudioEditing.playbackMix(for: asset, edits: edits, analysis: try await measure(edits),
                                                                 engines: .basic))
        let output = try await playThrough(mix, of: asset)
        let loudness = try #require(integratedLUFS(output))
        #expect(abs(loudness - lufs) < 0.15, "\(name) landed at \(loudness) LUFS")
        // The clap stays the loudest sound, right at the ceiling. At the social level the bed gets that loud too.
        try #require(output.count > clap.upperBound + 520)
        if name != "social" {
            let peak = output.map(abs).max() ?? 0
            #expect(output[(clap.lowerBound - 20)..<(clap.upperBound + 520)].map(abs).max() == peak, "\(name)")
        }
        let truePeak = AudioTruePeak.measureDBTP(interleaved: output, channels: 1)
        #expect(truePeak <= AudioTruePeak.defaultCeilingDB + 0.01 && truePeak > AudioTruePeak.defaultCeilingDB - 1,
                "\(name) peaked at \(truePeak) dBTP")
    }

    // An exported file lands on its preset's target too.
    var grade = Grade()
    grade.audio = normalized
    let output = directory.appending(path: "social.mp4")
    try await export(source, grade: grade, to: output, preset: "whatsapp")
    let decoded = try await decodeAudio(output)
    let exported = try #require(integratedLUFS(decoded.samples, channels: decoded.channels, rate: decoded.rate))
    #expect(abs(exported + 14) < 0.5, "exported at \(exported) LUFS")
}

// MARK: - Decoded AAC ceilings

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(3))) func aacDeliveriesMeetTheirDecodedTruePeakCeiling() async throws {
    let directory = try scratchDirectory("LuttyCodecCeiling")
    defer { try? FileManager.default.removeItem(at: directory) }
    // A quiet bed with a sharp clap and an fs/4 burst whose true peak sits 3 dB above its samples.
    var noise = TestNoise(seed: 77)
    var bed = 0.0
    let source = try await makeAudioClip(in: directory, name: "bed", channels: 2, seconds: 1.5) { frame, channel in
        if channel == 0 { bed = 0.9 * bed + 0.1 * noise.next() }
        if (24_000..<24_240).contains(frame) { return Float(0.8 * noise.next()) }
        if (48_000..<48_480).contains(frame) {
            return Float(0.7 * sin(2 * .pi * 12_000 * Double(frame) / 48_000 + .pi / 4))
        }
        return Float(0.08 * bed)
    }
    var grade = Grade()
    grade.audio.normalizeLoudness = true
    grade.audio.loudnessTarget = .social
    let cases: [(name: String, kbps: String, ceiling: Double, codec: AudioFormatID)] = [
        ("aac-160", "160", -1, kAudioFormatMPEG4AAC),
        ("he-aac-64", "64", -2, kAudioFormatMPEG4AAC_HE),
    ]
    for item in cases {
        let output = directory.appending(path: "\(item.name).mp4")
        try await export(source, grade: grade, to: output, preset: "custom",
                         settings: ["format": "mp4", "codec": "h264", "audioMode": "stereo", "audioKbps": item.kbps])
        let decoded = try await decodeAudio(output)
        #expect(decoded.formatID == item.codec, "\(item.name) stored format \(decoded.formatID), expected \(item.codec)")
        #expect(decoded.storedChannels == 2 && decoded.channels == 2)
        #expect(decoded.rate == 48_000 || decoded.rate == 24_000 || decoded.rate == 44_100)
        #expect(decoded.frames >= Int(1.5 * decoded.rate) - 2048, "\(item.name) decoded \(decoded.frames) frames")
        let annex2 = AudioTruePeak.measureDBTP(interleaved: decoded.samples, channels: 2)
        let reference = referenceTruePeakDB(decoded.samples, channels: 2)
        #expect(annex2 <= item.ceiling + AudioCodecCeiling.margin, "\(item.name) decoded at \(annex2) dBTP")
        // Annex 2 reads broadband transients a few tenths of a decibel below an 8× reference.
        #expect(reference - annex2 < 0.4 && reference <= item.ceiling + 0.4,
                "\(item.name) reference meter read \(reference) dBTP against Annex 2's \(annex2)")
        #expect(annex2 > item.ceiling - 2.5, "\(item.name) lost its peaks: \(annex2) dBTP")
    }
}

// MARK: - Preview against export

/// Every stage delays the sound. The limiter always runs; the noise model adds its own delay.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)), arguments: [(3.0, 0.0), (0.0, 0.01)])
func previewMixPlaysEveryFrameOfTheExportInPlace(trebleDB: Double, noiseReduction: Double) async throws {
    let directory = try scratchDirectory("LuttyPreviewAlign")
    defer { try? FileManager.default.removeItem(at: directory) }
    let frames = 24_000
    let source = try await makeAudioClip(in: directory, name: "clicks", seconds: 0.5) { frame, _ in
        frame == 0 || frame == frames - 1 || frame == 12_345 ? 0.5 : 0
    }
    var grade = Grade()
    grade.audio.gainDB = -1
    grade.audio.trebleDB = trebleDB
    grade.audio.noiseReduction = noiseReduction
    let asset = AVURLAsset(url: source)
    let mix = try #require(try await AudioEditing.playbackMix(for: asset, edits: grade.audio))
    let preview = try await playThrough(mix, of: asset)
    let output = directory.appending(path: "clicks-export.mov")
    try await export(source, grade: grade, to: output, preset: "high-def-video")
    let exported = try await decodeAudio(output)
    // Preview renders the export's chain ahead on its own reader, so it plays every frame the
    // export writes, in place, through the chain's drained tail.
    #expect(preview.count == frames, "preview played \(preview.count) frames")
    #expect(exported.frames == frames, "exported \(exported.frames) frames")
    let previewClicks = preview.indices.filter { abs(preview[$0]) > 0.2 }
    let exportClicks = exported.samples.indices.filter { abs(exported.samples[$0]) > 0.2 }
    #expect(previewClicks == [0, 12_345, frames - 1], "preview clicks at \(previewClicks)")
    #expect(exportClicks == [0, 12_345, frames - 1], "export clicks at \(exportClicks)")
    let difference = zip(preview, exported.samples).map { abs($0 - $1) }.max() ?? 1
    #expect(difference < 1e-4, "preview differed from export by \(difference)")
    if trebleDB == 0 {
        #expect(abs(abs(exported.samples[12_345]) - 0.5 * Float(pow(10, -1.0 / 20))) < 0.02)
    }
}
