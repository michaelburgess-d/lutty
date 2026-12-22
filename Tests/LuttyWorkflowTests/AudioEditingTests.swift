import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Test(.fastTest, .timeLimit(.minutes(1))) func audioEditsRoundTripThroughHistoryRecipeAndAutomation() throws {
    let source = URL(fileURLWithPath: "/clip.mov")
    let original = Grade()
    var edited = original
    edited.audio.voiceMode = .isolate
    edited.audio.leftMuted = true
    edited.audio.setEQGain(4, for: .highMid, channel: .left)

    let change = EditHistoryChange(media: source, before: original, after: edited)
    #expect(change.inferredScope == .audio)
    var history = EditHistory()
    let recorded = history.record([change], label: change.inferredLabel, scope: .audio)
    #expect(recorded)
    #expect(history.perform(.undo, scope: .audio, current: { _ in edited }, currentMark: { _ in .unmarked })?.grades[source]?.audio.isNeutral == true)
    #expect(history.perform(.redo, scope: .audio, current: { _ in original }, currentMark: { _ in .unmarked })?.grades[source]?.audio == edited.audio)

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
    other.audio.setEQGain(-2, for: .lowMid, channel: .left)
    other.audio.setEQGain(3, for: .highMid, channel: .right)
    let replayed = try prepared.apply(to: other, isVideo: true)
    #expect(replayed.audio.voiceMode == .isolate && replayed.audio.leftMuted)
    #expect(replayed.audio.midDB == 3)
    #expect(replayed.audio.eqGain(for: .highMid, channel: .left) == 4)
    #expect(replayed.audio.eqGain(for: .highMid, channel: .right) == 3)
    #expect(replayed.audio.eqGain(for: .lowMid, channel: .left) == -2)
    #expect(throws: LuttyError.self) { try prepared.apply(to: other, isVideo: false) }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func audioWaveformAndProductionExportUseEditedSound() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAudio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let silent = directory.appending(path: "silent.mp4")
    try await writeTestVideo(to: silent, frameCount: 45) { _ in (128, 128, 128) }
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
    grade.audio.setEQGain(9, for: .lowMid, channel: .left)
    grade.audio.setEQGain(-9, for: .mid, channel: .right)
    let equalized = directory.appending(path: "equalized.mp4")
    try await ProductionExport.run(source: source, grade: grade, destination: equalized, preset: "custom",
                                   aspect: "keep", includeLocation: false, settings: ["format": "mp4", "codec": "h264"])
    let exportedEQ = try #require(await AudioEditing.waveform(from: equalized))
    #expect((exportedEQ.left.max() ?? 0) > 0.29)
    #expect((exportedEQ.right.max() ?? 1) < 0.073)
    grade.audio = AudioEdits()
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
