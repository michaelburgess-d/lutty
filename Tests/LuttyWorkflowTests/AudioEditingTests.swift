import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func audioWaveformAndProductionExportUseEditedSound() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAudio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let silent = directory.appending(path: "silent.mp4")
    try await writeTestVideo(to: silent, frameCount: 45) { _ in (128, 128, 128) }
    #expect(try await AudioEditing.waveform(from: silent) == nil)
    let source = try await makeAudioClip(in: directory, name: "stereo", channels: 2, seconds: 1.5) { frame, channel in
        let (amplitude, frequency) = channel == 0 ? (0.16, 440.0) : (0.08, 720.0)
        return Float(amplitude * sin(2 * .pi * frequency * Double(frame) / 48_000))
    }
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

    let mono = directory.appending(path: "mono.mp4")
    try await ProductionExport.run(source: source, grade: grade, destination: mono, preset: "custom",
                                   aspect: "keep", includeLocation: false,
                                   settings: ["format": "mp4", "codec": "h264", "audioMode": "mono", "audioKbps": "96"])
    let downmix = try #require(await AudioEditing.waveform(from: mono))
    #expect(downmix.channelCount == 1 && downmix.right.allSatisfy { $0 == 0 })
    #expect((downmix.left.max() ?? 0) > 0.07)

    // Muting one side silences that side only. Muting the clip silences it but keeps its track, and removing takes it away.
    let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: 2, outputChannels: 2,
                                       ceilingDB: AudioTruePeak.defaultCeilingDB, sourceLayout: nil, aac: nil)
    let tone = [Float](repeating: 0.1, count: 9_600)
    let halfMuted = try renderDelivery(tone, delivery: delivery, edits: grade.audio)[4_800...]
    #expect(stride(from: 4_800, to: 9_600, by: 2).allSatisfy { halfMuted[$0] == 0 && halfMuted[$0 + 1] > 0.05 })
    grade.audio.muted = true
    let muted = try await ProductionExport.plan(source: source, grade: grade, destination: directory.appending(path: "muted.mov"),
                                                preset: "high-def-video", aspect: "keep")
    #expect(muted.audioMode != .none)
    #expect(try renderDelivery(tone, delivery: delivery, edits: grade.audio).allSatisfy { $0 == 0 })
    grade.audio.removed = true
    let removed = try await ProductionExport.plan(source: source, grade: grade, destination: directory.appending(path: "removed.mov"),
                                                  preset: "high-def-video", aspect: "keep")
    #expect(removed.audioMode == .none)
}
