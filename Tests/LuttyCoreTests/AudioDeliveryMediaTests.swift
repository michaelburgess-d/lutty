import AVFoundation
import Foundation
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
    let removed = grade.timeline.split(at: 0.6, sourceDuration: 2)
    _ = grade.timeline.split(at: 1.0, sourceDuration: 2)
    try #require(grade.timeline.delete(segmentID: try #require(removed), sourceDuration: 2))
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
    let removed = timeline.split(at: 0.6, sourceDuration: 2)
    _ = timeline.split(at: 1.0, sourceDuration: 2)
    try #require(timeline.delete(segmentID: try #require(removed), sourceDuration: 2))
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
    let first = cuts.split(at: 0.6, sourceDuration: 2)
    _ = cuts.split(at: 1.0, sourceDuration: 2)
    try #require(cuts.delete(segmentID: try #require(first), sourceDuration: 2))
    var grade = Grade()
    grade.timeline = cuts
    let asset = try await cuts.asset(from: source)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    #expect(try await AudioEditing.boundaryPlan(for: track).crossfades.count == 1)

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
    let reader = try AVAssetReader(asset: asset)
    let mixed = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: AudioEditing.floatPCM)
    mixed.audioMix = mix
    reader.add(mixed)
    try #require(reader.startReading())
    var preview: [Float] = []
    while let sample = mixed.copyNextSampleBuffer() {
        try sample.withAudioBufferList { buffers, _ in
            let data = try #require(buffers.first?.mData?.assumingMemoryBound(to: Float.self))
            preview += UnsafeBufferPointer(start: data, count: sample.numSamples)
        }
    }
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
        ("aac-96", "96", -2, kAudioFormatMPEG4AAC),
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

// MARK: - Preset targets

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(2))) func automaticTargetsFollowThePresetInPlanAndLoudness() async throws {
    let directory = try scratchDirectory("LuttyTargets")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "speech", seconds: 1) { frame, _ in
        tone(frame, amplitude: 0.03)
    }
    var automatic = Grade()
    automatic.audio.normalizeLoudness = true
    func plan(_ grade: Grade, _ preset: String) async throws -> ProductionExport.Plan {
        try await ProductionExport.plan(source: source, grade: grade, destination: directory.appending(path: "plan.mp4"),
                                        preset: preset, aspect: "keep")
    }
    #expect(try await plan(automatic, "youtube-1080p").loudnessTarget == .social)
    #expect(try await plan(automatic, "custom").loudnessTarget == .podcast)
    var podcast = automatic
    podcast.audio.loudnessTarget = .podcast
    #expect(try await plan(podcast, "youtube-1080p").loudnessTarget == .podcast)
    var broadcast = automatic
    broadcast.audio.loudnessTarget = .broadcast
    #expect(try await plan(broadcast, "whatsapp").loudnessTarget == .broadcast)
    #expect(try await plan(Grade(), "youtube-1080p").loudnessTarget == nil)
    let legacy = try JSONDecoder().decode(AudioEdits.self, from: Data(#"{"normalizeLoudness":true}"#.utf8))
    var legacyGrade = Grade()
    legacyGrade.audio = legacy
    #expect(try await plan(legacyGrade, "youtube-1080p").loudnessTarget == .podcast)
    let decodedPlan = try JSONDecoder().decode(ProductionExport.Plan.self,
                                               from: try JSONEncoder().encode(try await plan(automatic, "whatsapp")))
    #expect(decodedPlan.loudnessTarget == .social)

    // A fresh social job lands at −14 LUFS; the explicit Podcast override on the same preset at −16.
    for (grade, expected) in [(automatic, -14.0), (podcast, -16.0)] {
        let output = directory.appending(path: "target\(expected).mp4")
        try await export(source, grade: grade, to: output, preset: "whatsapp")
        let decoded = try await decodeAudio(output)
        let lufs = referenceToneLUFS(decoded, weights: [Double](repeating: 1, count: decoded.channels),
                                     frames: Int(0.2 * decoded.rate)..<Int(0.8 * decoded.rate))
        #expect(abs(lufs - expected) < 0.3, "expected \(expected), read \(lufs) LUFS")
    }
}

// MARK: - Short clips and preview alignment

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func shortClipAnalysisMatchesTheExportedFrames() async throws {
    let directory = try scratchDirectory("LuttyShort")
    defer { try? FileManager.default.removeItem(at: directory) }
    // 150 ms: shorter than one gating block, so any extra latency frames would dilute the measurement.
    let frames = 7_200
    let source = try await makeAudioClip(in: directory, name: "short", seconds: Double(frames) / 48_000) { frame, _ in
        tone(frame, amplitude: 0.02)
    }
    var grade = Grade()
    grade.audio.normalizeLoudness = true
    grade.audio.loudnessTarget = .podcast
    let output = directory.appending(path: "short-export.mov")
    try await export(source, grade: grade, to: output, preset: "high-def-video")
    let decoded = try await decodeAudio(output)
    #expect(abs(decoded.frames - frames) <= 1, "exported \(decoded.frames) of \(frames) frames")
    let lufs = referenceToneLUFS(decoded, weights: [1], frames: 0..<frames)
    #expect(abs(lufs + 16) < 0.15, "150 ms clip landed at \(lufs) LUFS")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func previewMixPlaysEveryFrameOfTheExportInPlace() async throws {
    let directory = try scratchDirectory("LuttyPreviewAlign")
    defer { try? FileManager.default.removeItem(at: directory) }
    let frames = 24_000
    let source = try await makeAudioClip(in: directory, name: "clicks", seconds: 0.5) { frame, _ in
        frame == 0 || frame == frames - 1 || frame == 12_345 ? 0.5 : 0
    }
    var grade = Grade()
    grade.audio.gainDB = -1
    grade.audio.trebleDB = 3
    let asset = AVURLAsset(url: source)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let mix = try #require(try await AudioEditing.playbackMix(for: asset, edits: grade.audio))
    let reader = try AVAssetReader(asset: asset)
    let mixed = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: AudioEditing.floatPCM)
    mixed.audioMix = mix
    reader.add(mixed)
    try #require(reader.startReading())
    var preview: [Float] = []
    while let sample = mixed.copyNextSampleBuffer() {
        try sample.withAudioBufferList { buffers, _ in
            let data = try #require(buffers.first?.mData?.assumingMemoryBound(to: Float.self))
            preview += UnsafeBufferPointer(start: data, count: sample.numSamples)
        }
    }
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
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func tapClientLivesOnlyAsLongAsItsMix() async throws {
    let directory = try scratchDirectory("LuttyTapLifetime")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "life", seconds: 0.2) { frame, _ in tone(frame, amplitude: 0.1) }
    let asset = AVURLAsset(url: source)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    weak var client: AudioPlayerTap?
    do {
        let made = try AudioPlayerTap.makeWithClient(edits: AudioEdits(), gain: 1, boundaries: .empty, channelLabels: nil,
                                                     channels: 1, meterOutput: true, stages: nil)
        client = made.client
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = made.tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        // Attach, prepare, and read twice: the second reader prepares the same tap again.
        for _ in 0..<2 {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: AudioEditing.floatPCM)
            output.audioMix = mix
            reader.add(output)
            try #require(reader.startReading())
            while output.copyNextSampleBuffer() != nil {}
        }
        #expect(client != nil)
    }
    // Readers release their taps asynchronously; allow a moment for finalize.
    for _ in 0..<50 where client != nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(client == nil, "the tap client outlived its mix")
}

// MARK: - Release evidence: decoded AAC deliveries metered by FFmpeg

/// Integrated loudness and true peak of the first audio stream from FFmpeg's EBU R 128 filter.
private func ffmpegLoudness(of file: URL, tools: FFmpegTools) async throws -> (lufs: Double, truePeak: Double) {
    let data = try await FFmpegCall.run(tools.ffmpeg, arguments: [
        "-hide_banner", "-nostdin", "-nostats", "-i", file.path, "-map", "0:a:0",
        "-af", "ebur128=peak=true", "-f", "null", "-",
    ], title: "measure decoded audio", timeout: .seconds(15), captureStandardError: true)
    let log = String(decoding: data, as: UTF8.self)
    let marker = try #require(log.range(of: "Summary:", options: .backwards))
    let summary = String(log[marker.upperBound...])
    func value(_ pattern: String) throws -> Double {
        let regex = try NSRegularExpression(pattern: pattern)
        let match = try #require(regex.firstMatch(in: summary, range: NSRange(summary.startIndex..., in: summary)))
        return try #require(Double(summary[Range(match.range(at: 1), in: summary)!]))
    }
    return (try value(#"I:\s*([-\d.]+) LUFS"#), try value(#"Peak:\s*([-\d.]+) dBFS"#))
}

/// The four cases of the integrated release check (decoded-audio-delivery/compare.py): a 44.1 kHz
/// dual-mono bed of 440 Hz and 997 Hz with an fs/4 burst each second, delivered as Custom AAC.
/// Before the repair the mono cases read 3 LU low and every decoded true peak exceeded its ceiling.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(3)), .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
func releaseEvidenceDeliveriesMeetTargetAndDecodedCeiling() async throws {
    let tools = try FFmpegTools()
    let directory = try scratchDirectory("LuttyReleaseAudio")
    defer { try? FileManager.default.removeItem(at: directory) }
    let rate = 44_100.0
    let source = try await makeAudioClip(in: directory, name: "dual-mono", rate: rate, channels: 2, seconds: 2) { frame, _ in
        let time = Double(frame) / rate
        let pulse = frame % Int(rate)
        let value = (10_000..<10_032).contains(pulse)
            ? 0.94 * sin(2 * .pi * rate / 4 * time + .pi / 4)
            : 0.055 * sin(2 * .pi * 440 * time) + 0.022 * sin(2 * .pi * 997 * time)
        // 16-bit, as the evidence's WAV source.
        return Float((value * 32_767).rounded() / 32_767)
    }
    let cases: [(mode: String, target: AudioEdits.LoudnessTarget, kbps: Int)] = [
        ("stereo", .social, 160), ("mono", .social, 96), ("stereo", .podcast, 96), ("mono", .broadcast, 48),
    ]
    for item in cases {
        var grade = Grade()
        grade.audio.normalizeLoudness = true
        grade.audio.loudnessTarget = item.target
        let output = directory.appending(path: "\(item.mode)-\(item.target.rawValue)-\(item.kbps).mp4")
        try await export(source, grade: grade, to: output, preset: "custom",
                         settings: ["audioMode": item.mode, "audioKbps": String(item.kbps)])
        let channels = item.mode == "mono" ? 1 : 2
        let ceiling = AudioTruePeak.ceilingDB(aacBitrate: item.kbps * 1_000, channels: channels)
        let decoded = try await decodeAudio(output)
        #expect(decoded.storedChannels == channels, "\(item) delivered \(decoded.storedChannels) channels")
        let measured = try await ffmpegLoudness(of: output, tools: tools)
        print("Release audio \(item.mode)-\(item.target.rawValue)-\(item.kbps): \(measured.lufs) LUFS, \(measured.truePeak) dBTP, ceiling \(ceiling)")
        #expect(abs(measured.lufs - item.target.lufs) <= 0.3, "\(item) read \(measured.lufs) LUFS")
        // FFmpeg prints one decimal; −1.0 meets a −1 dBTP ceiling.
        #expect(measured.truePeak <= ceiling, "\(item) decoded true peak \(measured.truePeak) dBTP above \(ceiling)")
        let annex2 = AudioTruePeak.measureDBTP(interleaved: decoded.samples, channels: decoded.channels)
        #expect(annex2 <= ceiling + AudioCodecCeiling.margin, "\(item) Annex 2 read \(annex2) dBTP")
    }
}
