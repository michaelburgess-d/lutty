import AVFoundation
import Foundation
import Testing
@testable import LuttyCore

@Test func audioEditsRoundTripThroughHistoryRecipeAndAutomation() throws {
    let source = URL(fileURLWithPath: "/clip.mov")
    let original = Grade()
    var edited = original
    edited.audio.voiceMode = .isolate
    edited.audio.leftMuted = true

    let change = EditHistoryChange(media: source, before: original, after: edited)
    #expect(change.inferredScope == .audio)
    var history = EditHistory()
    let recorded = history.record([change], label: change.inferredLabel, scope: .audio)
    #expect(recorded)
    #expect(history.perform(.undo, scope: .audio) { _ in edited }?.grades[source]?.audio.isNeutral == true)
    #expect(history.perform(.redo, scope: .audio) { _ in original }?.grades[source]?.audio == edited.audio)

    let recipe = try PortableEditRecipe(name: "Clarity", grade: edited, groups: [.audio])
    let data = try JSONEncoder().encode(recipe)
    let restored = try JSONDecoder().decode(PortableEditRecipe.self, from: data)
    #expect(try restored.applying(to: original, groups: [.audio], availableStyles: [:]).audio == edited.audio)

    let captured = try AutomationStep.capture(before: original, after: edited, title: "Isolate voice")
    let step = try #require(captured)
    let workflow = AutomationWorkflow(name: "Clarity", steps: [step])
    let prepared = try workflow.prepared(availableStyles: [:])
    var other = Grade()
    other.audio.midDB = 3
    let replayed = try prepared.apply(to: other, isVideo: true)
    #expect(replayed.audio.voiceMode == .isolate && replayed.audio.leftMuted)
    #expect(replayed.audio.midDB == 3)
    #expect(throws: LuttyError.self) { try prepared.apply(to: other, isVideo: false) }
}

@Test func stereoVoiceToolsSeparateCenteredAndSideSound() {
    let frames = 4_800
    var original = [Float](repeating: 0, count: 2 * frames)
    for frame in 0..<frames {
        let voice = 0.2 * sin(2 * .pi * 800 * Double(frame) / 48_000)
        let ambience = 0.2 * sin(2 * .pi * 300 * Double(frame) / 48_000)
        original[2 * frame] = Float(voice + ambience)
        original[2 * frame + 1] = Float(voice - ambience)
    }
    func midSide(_ pcm: [Float]) -> (center: Double, side: Double) {
        var center = 0.0
        var side = 0.0
        for frame in 500..<(pcm.count / 2) {
            let l = Double(pcm[frame * 2])
            let r = Double(pcm[frame * 2 + 1])
            center += (l + r) * (l + r)
            side += (l - r) * (l - r)
        }
        return (sqrt(center), sqrt(side))
    }
    func processed(_ mode: AudioEdits.VoiceMode) -> [Float] {
        var edits = AudioEdits()
        edits.voiceMode = mode
        return processPCM(original, channels: 2, edits: edits)
    }
    let source = midSide(original)
    let isolated = midSide(processed(.isolate))
    let reduced = midSide(processed(.reduce))
    #expect(isolated.center > source.center)
    #expect(isolated.side < 0.3 * source.side)
    #expect(reduced.center < 0.5 * source.center)
    #expect(reduced.side > 0.85 * source.side)
}

@Test func audioEqualizerAndNormalizationRespondToLevels() {
    let frames = 24_000
    func signal(_ hz: Double, _ amplitude: Double) -> [Float] {
        (0..<frames).map { Float(amplitude * sin(2 * .pi * hz * Double($0) / 48_000)) }
    }
    func peak(_ samples: [Float]) -> Float { samples.dropFirst(2_000).map(abs).max() ?? 0 }

    var edits = AudioEdits()
    edits.bassDB = 9
    edits.trebleDB = -9
    let bass = processPCM(signal(75, 0.15), channels: 1, edits: edits)
    let treble = processPCM(signal(9_000, 0.15), channels: 1, edits: edits)
    #expect(peak(bass) > 0.34 && peak(treble) < 0.085)

    func normalizationGain(_ samples: [Float]) -> Double {
        var meter = AudioLoudnessMeter(rate: 48_000, channels: 1)
        samples.withUnsafeBufferPointer {
            if let data = $0.baseAddress { meter.append(data, frames: $0.count, channels: 1) }
        }
        return meter.gain
    }
    #expect(normalizationGain(signal(440, 0.04)) > 4)
    #expect(normalizationGain(signal(440, 0.8)) < 0.4)
    #expect(normalizationGain(signal(440, 0)) == 1)
}

@Test func audioWaveformAndProductionExportUseEditedSound() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAudio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let silent = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Samples/Media/SLog3-Cine-MovingChart.mp4")
    #expect(try await AudioEditing.waveform(from: silent) == nil)
    let source = try await stereoFixture(video: silent, in: directory)
    let wave = try #require(await AudioEditing.waveform(from: source, bins: 24))
    #expect(wave.channelCount == 2 && wave.left.count == 24 && wave.right.count == 24)
    #expect((wave.left.max() ?? 0) > 0.14 && (wave.right.max() ?? 0) > 0.07)

    var chopped = TimelineEdits()
    chopped.rippleDelete = false
    let middle = chopped.split(at: 0.5, sourceDuration: 1.5)
    let gap = try #require(middle)
    let final = chopped.split(at: 1, sourceDuration: 1.5)
    try #require(final != nil)
    let deleted = chopped.delete(segmentID: gap, sourceDuration: 1.5)
    try #require(deleted)
    let waveformWithGap = try #require(await AudioEditing.waveform(from: source, timeline: chopped, bins: 24))
    #expect(waveformWithGap.left[10] == 0 && waveformWithGap.right[12] == 0)
    #expect(waveformWithGap.left[6] > 0.14 && waveformWithGap.right[18] > 0.07)

    let asset = AVURLAsset(url: source)
    var grade = Grade()
    grade.audio.normalizeLoudness = true
    grade.audio.leftMuted = true
    let analysis = try #require(await AudioEditing.measureLoudness(for: asset, edits: grade.audio))
    #expect(analysis.matches(asset, edits: grade.audio))
    grade.audio.gainDB = 2
    #expect(analysis.matches(asset, edits: grade.audio))
    grade.audio.voiceMode = .isolate
    #expect(!analysis.matches(asset, edits: grade.audio))
    grade.audio.voiceMode = .off
    let mix = try #require(await AudioEditing.playbackMix(for: asset, edits: grade.audio, analysis: analysis))
    #expect(mix.inputParameters.first?.audioTapProcessor != nil)

    let modified = directory.appending(path: "processed.mp4")
    try await ProductionExport.run(source: source, grade: grade, destination: modified, preset: "custom",
                                   aspect: "keep", includeLocation: false, settings: ["format": "mp4", "codec": "h264"])
    let processed = try #require(await AudioEditing.waveform(from: modified))
    #expect((processed.left.max() ?? 1) < 0.01)
    #expect((processed.right.max() ?? 0) > 0.14)

    let mono = directory.appending(path: "mono.mp4")
    try await ProductionExport.run(source: source, grade: grade, destination: mono, preset: "custom",
                                   aspect: "keep", includeLocation: false,
                                   settings: ["format": "mp4", "codec": "h264", "audioMode": "mono", "audioKbps": "96"])
    let downmix = try #require(await AudioEditing.waveform(from: mono))
    #expect(downmix.channelCount == 1 && downmix.right.allSatisfy { $0 == 0 })
    #expect((downmix.left.max() ?? 0) > 0.07)

    grade.audio.muted = true
    let muted = directory.appending(path: "muted.mov")
    try await ProductionExport.run(source: source, grade: grade, destination: muted, preset: "high-def-video",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let mutedSamples = try #require(await AudioEditing.waveform(from: muted))
    #expect(mutedSamples.channelCount == 2)
    #expect((mutedSamples.left + mutedSamples.right).allSatisfy { $0 == 0 })

    grade.audio.removed = true
    let removed = directory.appending(path: "removed.mov")
    let plan = try await ProductionExport.plan(source: source, grade: grade, destination: removed,
                                               preset: "high-def-video", aspect: "keep")
    #expect(plan.audioMode == .none)
    try await ProductionExport.run(source: source, grade: grade, destination: removed, preset: "high-def-video",
                                   aspect: "keep", includeLocation: false, settings: [:])
    #expect(try await AudioEditing.waveform(from: removed) == nil)
}

private func stereoFixture(video: URL, in directory: URL) async throws -> URL {
    let audio = directory.appending(path: "stereo.wav")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 72_000))
    let samples = try #require(buffer.floatChannelData)
    buffer.frameLength = buffer.frameCapacity
    for index in 0..<Int(buffer.frameLength) {
        samples[0][index] = 0.16 * sin(Float(index) * (2 * .pi * 440 / 48_000))
        samples[1][index] = 0.08 * sin(Float(index) * (2 * .pi * 720 / 48_000))
    }
    do {
        let file = try AVAudioFile(forWriting: audio, settings: format.settings)
        try file.write(from: buffer)
    }
    let composition = AVMutableComposition()
    let timeRange = CMTimeRange(start: .zero, duration: CMTime(value: 3, timescale: 2))
    for (url, type): (URL, AVMediaType) in [(video, .video), (audio, .audio)] {
        let asset = AVURLAsset(url: url)
        let input = try #require(try await asset.loadTracks(withMediaType: type).first)
        let track = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        try track.insertTimeRange(timeRange, of: input, at: .zero)
    }
    let writer = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    let source = directory.appending(path: "fixture.mov")
    writer.outputURL = source
    writer.outputFileType = .mov
    await writer.export()
    guard writer.status == .completed else { throw writer.error ?? LuttyError.message("Could not create stereo fixture.") }
    return source
}

private func processPCM(_ input: [Float], channels: Int, edits: AudioEdits) -> [Float] {
    let frames = input.count / channels
    var processor = AudioProcessor(edits: edits, rate: 48_000, channels: channels)
    var samples = input
    samples.withUnsafeMutableBytes { data in
        var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: UInt32(channels), mDataByteSize: UInt32(data.count), mData: data.baseAddress))
        withUnsafeMutablePointer(to: &buffers) {
            processor.process(UnsafeMutableAudioBufferListPointer($0), frames: frames)
        }
    }
    return samples
}
