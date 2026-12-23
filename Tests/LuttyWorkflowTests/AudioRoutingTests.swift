import AVFoundation
import Foundation
import Testing
import LuttyTestSupport
@testable import LuttyCore
@testable import LuttyWorkflow

// Channel routing, mono EQ and AAC calibration choices, exercised through the shipping renderer and
// export. Signals are generated tones and impulses of a few seconds at most.

// MARK: - Helpers

/// Where a speaker belongs in a stereo fold-down, written out independently of the shipping table.
private enum Side { case left, right, centre, lfe }

private func side(of label: AudioChannelLabel) -> (Side, Float) {
    let minus3 = Float(1 / sqrt(2.0))
    switch label {
    case kAudioChannelLabel_Left: return (.left, 1)
    case kAudioChannelLabel_Right: return (.right, 1)
    case kAudioChannelLabel_Center: return (.centre, minus3)
    case kAudioChannelLabel_LFEScreen: return (.lfe, 0)
    case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_LeftSideSurround,
         kAudioChannelLabel_VerticalHeightLeft, kAudioChannelLabel_LeftTopRear:
        return (.left, minus3)
    case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RearSurroundRight, kAudioChannelLabel_RightSideSurround,
         kAudioChannelLabel_VerticalHeightRight, kAudioChannelLabel_RightTopRear:
        return (.right, minus3)
    default:
        Issue.record("Unexpected label \(label) in a test layout")
        return (.centre, 0)
    }
}

/// Expected stereo gains for `labels`, normalised so a coherent full-scale input stays at full scale.
private func expectedStereoGains(_ labels: [AudioChannelLabel]) -> [[Float]] {
    let rows: [[Float]] = labels.map { label in
        let (placement, gain) = side(of: label)
        switch placement {
        case .left: return [gain, 0]
        case .right: return [0, gain]
        case .centre: return [gain, gain]
        case .lfe: return [0, 0]
        }
    }
    let norm = max(1, rows.reduce(Float(0)) { $0 + $1[0] }, rows.reduce(Float(0)) { $0 + $1[1] })
    return rows.map { $0.map { $0 / norm } }
}

private let surroundLabels: [(name: String, tag: AudioChannelLayoutTag, labels: [AudioChannelLabel])] = [
    ("AAC 5.1", kAudioChannelLayoutTag_AAC_5_1,
     [kAudioChannelLabel_Center, kAudioChannelLabel_Left, kAudioChannelLabel_Right,
      kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround, kAudioChannelLabel_LFEScreen]),
    ("MPEG 5.1 C", kAudioChannelLayoutTag_MPEG_5_1_C,
     [kAudioChannelLabel_Left, kAudioChannelLabel_Center, kAudioChannelLabel_Right,
      kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround, kAudioChannelLabel_LFEScreen]),
    ("CICP 19", kAudioChannelLayoutTag_CICP_19,
     [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center, kAudioChannelLabel_LFEScreen,
      kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
      kAudioChannelLabel_LeftSideSurround, kAudioChannelLabel_RightSideSurround,
      kAudioChannelLabel_VerticalHeightLeft, kAudioChannelLabel_VerticalHeightRight,
      kAudioChannelLabel_LeftTopRear, kAudioChannelLabel_RightTopRear]),
]

private func scratch(_ name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

private func rmsDB(_ samples: some Collection<Float>) -> Double {
    let meanSquare = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count))
    return 10 * log10(max(meanSquare, 1e-20))
}

// MARK: - Surround routing

@Test(.fastTest, .timeLimit(.minutes(1))) func namedSurroundLayoutsRouteEachSpeakerByItsLabel() throws {
    for layout in surroundLabels {
        let data = taggedLayoutData(layout.tag)
        let channels = layout.labels.count
        // Core Audio keeps the named tag while filling the descriptions; the labels must still be read.
        #expect(AudioChannelLayoutLabels.labels(in: data, channelCount: channels) == layout.labels, "\(layout.name)")
        #expect(AudioDownmixer.channelLabels(sourceChannels: channels, layoutData: data) == layout.labels)

        let gains = try deliveredGains(sourceChannels: channels, outputChannels: 2, layout: data)
        let expected = expectedStereoGains(layout.labels)
        for (index, label) in layout.labels.enumerated() {
            let (left, right) = (gains[index][0], gains[index][1])
            #expect(abs(left - expected[index][0]) < 1e-4 && abs(right - expected[index][1]) < 1e-4,
                    "\(layout.name) label \(label) delivered [\(left), \(right)], expected \(expected[index])")
            switch side(of: label).0 {
            case .lfe: #expect(abs(left) < 1e-6 && abs(right) < 1e-6, "\(layout.name) LFE reached the stereo mix")
            case .centre: #expect(left > 0.1 && abs(left - right) < 1e-6, "\(layout.name) centre is not symmetric")
            case .left: #expect(left > 0.1 && abs(right) < 1e-6, "\(layout.name) label \(label) leaked right")
            case .right: #expect(right > 0.1 && abs(left) < 1e-6, "\(layout.name) label \(label) leaked left")
            }
        }
        #expect(gains.reduce(Float(0)) { $0 + abs($1[0]) } <= 1 + 1e-4)
        #expect(gains.reduce(Float(0)) { $0 + abs($1[1]) } <= 1 + 1e-4)

        // Mono: the LFE stays out and the left and right speakers of each pair are balanced.
        let mono = try deliveredGains(sourceChannels: channels, outputChannels: 1, layout: data)
        #expect(mono.reduce(Float(0)) { $0 + abs($1[0]) } <= 1 + 1e-4)
        for (index, label) in layout.labels.enumerated() where side(of: label).0 == .lfe {
            #expect(abs(mono[index][0]) < 1e-6, "\(layout.name) LFE reached the mono mix")
        }
        let left = layout.labels.firstIndex(of: kAudioChannelLabel_Left)!
        let right = layout.labels.firstIndex(of: kAudioChannelLabel_Right)!
        #expect(abs(mono[left][0] - mono[right][0]) < 1e-6)
    }

    // The loudness meter reads the same labels: the AAC order weights its LFE, not its right surround, as zero.
    let aac = taggedLayoutData(kAudioChannelLayoutTag_AAC_5_1)
    let weights = aac.withUnsafeBytes { AudioLoudnessMeter.weights(layout: $0, channelCount: 6) }
    #expect(weights == [1, 1, 1, 1.41, 1.41, 0])

    // Without a layout to read: alike stereo channels fold to mono at their own level, and mono fills both sides.
    // Edits and the limiter come first, so −1 dB of gain is on every output.
    var quieter = AudioEdits()
    quieter.gainDB = -1
    let tone = (0..<480).map { Float(0.25 * sin(2 * .pi * 997 * Double($0) / 48_000)) }
    for (input, output) in [(2, 1), (1, 2)] {
        let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: input, outputChannels: output,
                                           ceilingDB: -1, sourceLayout: nil, aac: nil)
        let delivered = try renderDelivery(tone.flatMap { [Float](repeating: $0, count: input) }, delivery: delivery, edits: quieter)
        let expected = tone.flatMap { [Float](repeating: $0 * Float(pow(10, -1.0 / 20)), count: output) }
        #expect(delivered.count == expected.count)
        #expect(zip(delivered, expected).allSatisfy { abs($0 - $1) < 1e-5 }, "\(input) to \(output) channels")
    }
}

// MARK: - Edits on a mono track

/// The mono inspector edits Left. Panel edit, history, recipe and Automation replay must all reach the
/// delivered mono lane, and undo must restore it.
@Test(.fastTest, .timeLimit(.minutes(1))) func monoTrackFollowsTheInspectorsEQThroughHistoryRecipeAndAutomation() throws {
    let rate = 48_000.0
    let frames = 24_000
    let tone = (0..<frames).map { Float(0.05 * sin(2 * .pi * 1_250 * Double($0) / rate)) }
    let delivery = AudioDeliveryFormat(sampleRate: rate, sourceChannels: 1, outputChannels: 1,
                                       ceilingDB: AudioTruePeak.defaultCeilingDB,
                                       sourceLayout: taggedLayoutData(kAudioChannelLayoutTag_Mono), aac: nil)
    func gainDB(_ edits: AudioEdits) throws -> Double {
        let settled = 12_000..<frames
        let output = try renderDelivery(tone, delivery: delivery, edits: edits)
        return rmsDB(output[settled]) - rmsDB(tone[settled])
    }

    // What AudioPanel writes for a mono track: the Mid slider on Left.
    let original = Grade()
    var edited = original
    edited.audio.setEQGain(6, for: .mid, channel: .left)
    let editedGain = try gainDB(edited.audio)
    #expect(abs(editedGain - 6) < 0.2)

    let source = URL(fileURLWithPath: "/mono.mov")
    let change = EditHistoryChange(media: source, before: original, after: edited)
    #expect(change.inferredScope == .audio)
    var history = EditHistory()
    let recorded = history.record([change], label: change.inferredLabel, scope: .audio)
    #expect(recorded)
    let undone = try #require(history.perform(.undo, scope: .audio, current: { _ in edited }, currentMark: { _ in .unmarked })?.grades[source]?.audio)
    let undoneGain = try gainDB(undone)
    #expect(abs(undoneGain) < 0.01)
    let redone = try #require(history.perform(.redo, scope: .audio, current: { _ in original }, currentMark: { _ in .unmarked })?.grades[source]?.audio)
    let redoneGain = try gainDB(redone)
    #expect(abs(redoneGain - 6) < 0.2)

    let recipe = try PortableEditRecipe(name: "Mono mid", grade: edited, groups: [.audio])
    let restored = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(recipe))
    let applied = try restored.applying(to: original, groups: [.audio], availableStyles: [:]).audio
    let recipeGain = try gainDB(applied)
    #expect(abs(recipeGain - 6) < 0.2)

    let captured = try AutomationStep.capture(before: original, after: edited, title: "Mono mid")
    let step = try #require(captured)
    let replayed = try AutomationWorkflow(name: "Mono mid", steps: [step]).prepared(availableStyles: [:])
        .apply(to: original, isVideo: true)
    let replayedGain = try gainDB(replayed.audio)
    #expect(abs(replayedGain - 6) < 0.2)

    // Shared settings still reach the mono lane, a Right-only override does not, and mutes keep their mono rule.
    var shared = AudioEdits()
    shared.setEQGain(6, for: .mid, channel: .both)
    let sharedGain = try gainDB(shared)
    #expect(abs(sharedGain - 6) < 0.2)
    var rightOnly = AudioEdits()
    rightOnly.setEQGain(6, for: .mid, channel: .right)
    let rightOnlyGain = try gainDB(rightOnly)
    #expect(abs(rightOnlyGain) < 0.01)
    for mute in [\AudioEdits.leftMuted, \AudioEdits.rightMuted] {
        var muted = edited.audio
        muted[keyPath: mute] = true
        let silent = try renderDelivery(tone, delivery: delivery, edits: muted)[12_000...]
        #expect(silent.allSatisfy { $0 == 0 })
    }

    // Replayed on a clip with its own sound edits, a step changes only what was recorded, side by side.
    var clearer = original
    clearer.audio.voiceMode = .isolate
    clearer.audio.leftMuted = true
    clearer.audio.setEQGain(4, for: .highMid, channel: .left)
    let recordedStep = try AutomationStep.capture(before: original, after: clearer, title: "Isolate voice")
    let prepared = try AutomationWorkflow(name: "Clarity", steps: [try #require(recordedStep)]).prepared(availableStyles: [:])
    var other = Grade()
    other.audio.midDB = 3
    other.audio.setEQGain(-2, for: .lowMid, channel: .left)
    other.audio.setEQGain(3, for: .highMid, channel: .right)
    let result = try prepared.apply(to: other, isVideo: true).audio
    #expect(result.voiceMode == .isolate && result.leftMuted && result.midDB == 3)
    #expect(result.eqGain(for: .highMid, channel: .left) == 4 && result.eqGain(for: .highMid, channel: .right) == 3)
    #expect(result.eqGain(for: .lowMid, channel: .left) == -2)
    #expect(throws: LuttyError.self) { try prepared.apply(to: other, isVideo: false) }
}

// MARK: - AAC calibration

private let calibrationDelivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: 1, outputChannels: 1,
                                                      ceilingDB: -1, sourceLayout: nil, aac: nil)

/// Decoded levels for one scripted calibration encode.
private typealias ScriptedLevels = (truePeakDB: Double, integratedLUFS: Double?)

/// Runs the shipping candidate selection over scripted decoded levels and records each candidate tried.
/// The last entry repeats when the search asks for more encodes than the script holds.
private func runSearch(_ levels: [ScriptedLevels], reference: Double?) async throws
    -> (chosen: AudioCodecCeiling.Candidate?, tried: [AudioCodecCeiling.Candidate]) {
    var tried: [AudioCodecCeiling.Candidate] = []
    let chosen = try await AudioCodecCeiling.selectCandidate(delivery: calibrationDelivery, gain: 1,
                                                             referenceLUFS: reference) { candidate, attempt in
        tried.append(candidate)
        return levels[min(attempt, levels.count - 1)]
    }
    return (chosen, tried)
}

/// Searches against a modelled encoder at a −2 dBTP ceiling and a −14 LUFS reference. It decodes `offset` LU quiet,
/// moves `response` LU per decibel of gain, and has peaks `crest` dB over its loudness. Its limiter holds peaks
/// 0.3 dB over the ceiling, at a cost of `loss` LU per decibel held.
private func searchEncoder(offset: Double, response: Double = 1, crest: Double, loss: Double = 0.8) async throws
    -> (chosen: AudioCodecCeiling.Candidate?, tried: Int, shortfall: Double?) {
    let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: 2, outputChannels: 2,
                                       ceilingDB: -2, sourceLayout: nil, aac: nil)
    var tried = 0
    var shortfall: Double?
    let chosen = try await AudioCodecCeiling.selectCandidate(
        delivery: delivery, gain: 1, referenceLUFS: -14, loudnessShortfall: { shortfall = $0 }
    ) { candidate, _ in
        tried += 1
        let raw = -14 - offset + response * 20 * log10(candidate.gain)
        let held = max(0, raw + crest - (candidate.limiterCeilingDB + 0.3))
        return (raw + crest - held, raw - loss * held)
    }
    return (chosen, tried, shortfall)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func calibrationKeepsTheBestVerifiedCandidate() async throws {
    #expect(AudioCodecCeiling.attempts == 8)
    let smallOvershoot: ScriptedLevels = (-0.99, -16.0)
    let overshoot: ScriptedLevels = (-0.5, -16.0)
    let quietButSafe: ScriptedLevels = (-1.2, -16.6)

    // Seven small overshoots, then a peak-safe encode that still misses loudness: the eighth settings win.
    let late = try await runSearch(Array(repeating: smallOvershoot, count: 7) + [quietButSafe], reference: -16)
    #expect(late.tried.count == 8)
    #expect(late.chosen == late.tried[7])
    #expect(late.tried[7].limiterCeilingDB < -1)

    // A verified but quiet first encode is kept when the louder retries all overshoot.
    let early = try await runSearch([quietButSafe] + Array(repeating: overshoot, count: 7), reference: -16)
    #expect(early.tried.count == 8)
    #expect(early.tried[1].gain > early.tried[0].gain)
    #expect(early.chosen == early.tried[0])

    // Of two verified encodes, the one closer to the reference is used.
    let closerLevels: [ScriptedLevels] = [(-1.5, -16.6), (-1.3, -16.3), overshoot]
    let closer = try await runSearch(closerLevels, reference: -16)
    #expect(closer.tried.count == 8)
    #expect(closer.chosen == closer.tried[1])

    // Nothing verified: no candidate, so calibration reports the encoder failure.
    let none = try await runSearch([overshoot], reference: -16)
    #expect(none.chosen == nil && none.tried.count == 8)

    // The reference already includes the manual trim, so a trimmed programme is accepted as it is.
    let trimmed = try await runSearch([(-7.0, -16.8)], reference: -16.8)
    #expect(trimmed.tried.count == 1 && trimmed.chosen == trimmed.tried[0] && trimmed.chosen?.gain == 1)

    // An encoder that comes out 2 LU quiet, or answers gain with less than its own size, is corrected in a few tries.
    let quiet = try await searchEncoder(offset: 2, crest: -12)
    let quietGain = try #require(quiet.chosen?.gain)
    #expect(abs(20 * log10(quietGain) - 2) < AudioCodecCeiling.loudnessTolerance)
    #expect(quiet.tried <= 3 && quiet.shortfall == nil)
    let shallow = try await searchEncoder(offset: 1.5, response: 0.7, crest: -12)
    #expect(shallow.chosen != nil && shallow.tried <= 4 && shallow.shortfall == nil, "took \(shallow.tried) encodes")

    // Peaks 13 dB over the loudness would need −1 dBTP to reach the target, and the ceiling is −2.
    // The ceiling wins and the shortfall is reported.
    let blocked = try await searchEncoder(offset: 3, crest: 13, loss: 1)
    #expect(blocked.chosen != nil && blocked.tried <= AudioCodecCeiling.attempts)
    let shortfall = try #require(blocked.shortfall)
    #expect(shortfall > AudioCodecCeiling.loudnessReachedLU)
}

/// A low-level tone exported with Normalize Loudness at two manual trims: the decoded AAC must move
/// by the trim, as the PCM master does.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(3))) func aacNormalizationKeepsTheManualTrim() async throws {
    let directory = try scratch("LuttyTrim")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "quiet", seconds: 2) { frame, _ in
        Float(0.02 * sin(2 * .pi * 997 * Double(frame) / 48_000))
    }
    let steady = 9_600..<86_400
    var pcm: [Double] = []
    var aac: [Double] = []
    for trim in [0.0, -6.0] {
        var grade = Grade()
        grade.audio.normalizeLoudness = true
        grade.audio.loudnessTarget = .podcast
        grade.audio.gainDB = trim
        let master = directory.appending(path: "pcm\(trim).mov")
        try await ProductionExport.run(source: source, grade: grade, destination: master, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: [:])
        let decodedMaster = try await decodeAudio(master)
        pcm.append(referenceToneLUFS(decodedMaster, weights: [1], frames: steady))
        let encoded = directory.appending(path: "aac\(trim).mp4")
        try await ProductionExport.run(source: source, grade: grade, destination: encoded, preset: "custom",
                                       aspect: "keep", includeLocation: false,
                                       settings: ["format": "mp4", "codec": "h264", "audioMode": "mono", "audioKbps": "96"])
        let decoded = try await decodeAudio(encoded)
        #expect(decoded.formatID == kAudioFormatMPEG4AAC)
        aac.append(referenceToneLUFS(decoded, weights: [1], frames: steady))
    }
    for (index, trim) in [0.0, -6.0].enumerated() {
        #expect(abs(pcm[index] - pcm[0] - trim) < 0.05, "PCM trim \(trim) moved \(pcm[index] - pcm[0]) LU")
        #expect(abs(aac[index] - aac[0] - trim) < 0.2, "AAC trim \(trim) moved \(aac[index] - aac[0]) LU")
        #expect(abs(aac[index] - pcm[index]) < 0.3, "AAC read \(aac[index]) LUFS, PCM \(pcm[index]) LUFS at trim \(trim)")
    }
}
