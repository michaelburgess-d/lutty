import AVFoundation
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

// Channel routing, mono EQ and AAC calibration choices, exercised through the shipping renderer and
// export. Signals are generated tones and impulses of a few seconds at most.

// MARK: - Helpers

/// A serialized layout that carries only `tag`, as a source file's track does.
func taggedLayoutData(_ tag: AudioChannelLayoutTag) -> Data {
    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag = tag
    return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
}

/// Renders interleaved source frames through `AudioExportRenderer`, the path every processed export
/// takes, and returns the delivered interleaved frames placed by their delivered frame index. The
/// chain's channel roles come from the source layout, as `AudioPipe` derives them.
func renderDelivery(_ input: [Float], delivery: AudioDeliveryFormat, edits: AudioEdits = AudioEdits(),
                    gain: Double = 1) throws -> [Float] {
    let labels = AudioChannelLayoutLabels.labels(in: delivery.sourceLayout, channelCount: delivery.sourceChannels)
    let renderer = try AudioExportRenderer(edits: edits, gain: gain, delivery: delivery, channelLabels: labels)
    let outputs = delivery.outputChannels
    var result = [Float](repeating: 0, count: input.count / delivery.sourceChannels * outputs)
    let sink: AudioExportRenderer.Sink = { samples, start in
        for (offset, value) in samples.enumerated() {
            let index = Int(start) * outputs + offset
            if index < result.count { result[index] = value }
        }
    }
    try input.withUnsafeBufferPointer { try renderer.render($0, at: 0, into: sink) }
    try renderer.finish(into: sink)
    return result
}

/// The delivered gain of each source channel into each output, from one impulse per channel in its
/// own 512-frame slot, rendered through the export renderer. Rows are source channels.
func deliveredGains(sourceChannels: Int, outputChannels: Int, layout: Data?) throws -> [[Float]] {
    let slot = 512
    let amplitude: Float = 0.5
    var input = [Float](repeating: 0, count: sourceChannels * slot * sourceChannels)
    for channel in 0..<sourceChannels {
        input[(channel * slot + 128) * sourceChannels + channel] = amplitude
    }
    let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: sourceChannels,
                                       outputChannels: outputChannels, ceilingDB: AudioTruePeak.defaultCeilingDB,
                                       sourceLayout: layout, aac: nil)
    let output = try renderDelivery(input, delivery: delivery)
    return (0..<sourceChannels).map { channel in
        (0..<outputChannels).map { target in
            let values = (channel * slot..<(channel + 1) * slot).map { output[$0 * outputChannels + target] }
            return (values.max { abs($0) < abs($1) } ?? 0) / amplitude
        }
    }
}

/// Fills a layout's channel descriptions in place.
private func setLabels(_ labels: [AudioChannelLabel], in layout: UnsafeMutablePointer<AudioChannelLayout>) {
    layout.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
    layout.pointee.mNumberChannelDescriptions = UInt32(labels.count)
    let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
    let descriptions = UnsafeMutableRawPointer(layout).advanced(by: offset)
        .assumingMemoryBound(to: AudioChannelDescription.self)
    for (index, label) in labels.enumerated() { descriptions[index].mChannelLabel = label }
}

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

// MARK: - Surround routing (review items 2 and 13)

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
}

@Test(.fastTest, .timeLimit(.minutes(1))) func channelLayoutReaderChecksEveryRead() {
    // Too short for a header.
    #expect(AudioChannelLayoutLabels.labels(in: Data(count: 11), channelCount: 1) == nil)
    // Descriptions claimed for six channels with room for two.
    var header = AudioChannelLayout()
    header.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
    header.mNumberChannelDescriptions = 6
    var short = Data(bytes: &header, count: MemoryLayout<AudioChannelLayout>.size)
    short.append(Data(count: MemoryLayout<AudioChannelDescription>.stride))
    #expect(AudioChannelLayoutLabels.labels(in: short, channelCount: 6) == nil)
    // A layout naming a different channel count is not used.
    #expect(AudioChannelLayoutLabels.labels(in: taggedLayoutData(kAudioChannelLayoutTag_AAC_5_1), channelCount: 8) == nil)
    // Explicit descriptions are read in order.
    let labels = [kAudioChannelLabel_Right, kAudioChannelLabel_Left]
    var described = Data(count: AudioChannelLayoutLabels.byteCount(descriptions: 2))
    described.withUnsafeMutableBytes { setLabels(labels, in: $0.baseAddress!.assumingMemoryBound(to: AudioChannelLayout.self)) }
    #expect(AudioChannelLayoutLabels.labels(in: described, channelCount: 2) == labels)
    #expect(AudioDownmixer.buildMatrix(sourceChannels: 2, targetChannels: 1, channelLayoutData: described) == [0.5, 0.5])
    // Discrete channels name no speakers, so a six-channel discrete source keeps the positional 5.1 fold-down.
    let discrete = taggedLayoutData(kAudioChannelLayoutTag_DiscreteInOrder | 6)
    #expect(AudioChannelLayoutLabels.labels(in: discrete, channelCount: 6)?.first == kAudioChannelLabel_Discrete_0)
    #expect(AudioDownmixer.buildMatrix(sourceChannels: 6, targetChannels: 2, channelLayoutData: discrete)
        == AudioDownmixer.buildMatrix(sourceChannels: 6, targetChannels: 2))
}

/// Each speaker plays a 997 Hz burst in its own quarter second; the stereo PCM master is decoded and
/// each burst's level is read per output channel.
@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(2))) func namedSurroundExportsRouteSpeakersThroughDecodedStereo() async throws {
    let directory = try scratch("LuttySurroundRouting")
    defer { try? FileManager.default.removeItem(at: directory) }
    let rate = 48_000.0
    let slot = 12_000
    let amplitude = 0.25
    let sideLayout = [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                      kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSideSurround, kAudioChannelLabel_RightSideSurround]
    let aac51 = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_AAC_5_1))
    let mpeg51C = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_C))
    let side51 = try describedLayout(sideLayout)
    let cases: [(String, AVAudioChannelLayout, [AudioChannelLabel])] = [
        ("aac51", aac51, surroundLabels[0].labels),
        ("mpeg51c", mpeg51C, surroundLabels[1].labels),
        ("side51", side51, sideLayout),
    ]
    for (name, layout, labels) in cases {
        let channels = labels.count
        let source = try await makeAudioClip(in: directory, name: name, channels: channels, channelLayout: layout,
                                             seconds: Double(channels * slot) / rate) { frame, channel in
            let position = frame - channel * slot
            guard position >= 1_200, position < slot - 1_200 else { return 0 }
            return Float(amplitude * sin(2 * .pi * 997 * Double(frame) / rate))
        }
        let sourceTrack = try #require(try await AVURLAsset(url: source).loadTracks(withMediaType: .audio).first)
        let description = try #require(try await sourceTrack.load(.formatDescriptions).first)
        #expect(AudioEditing.channelLabels(for: description) == labels, "\(name) source labels")

        let output = directory.appending(path: "\(name)-stereo.mov")
        try await ProductionExport.run(source: source, grade: Grade(), destination: output, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: ["audioMode": "stereo"])
        let decoded = try await decodeAudio(output)
        #expect(decoded.channels == 2 && decoded.rate == rate)
        let expected = expectedStereoGains(labels)
        let (left, right) = (decoded.channel(0), decoded.channel(1))
        for (index, label) in labels.enumerated() {
            let window = (index * slot + 2_400)..<(index * slot + slot - 2_400)
            let levels = [rmsDB(left[window]), rmsDB(right[window])]
            let reference = 20 * log10(amplitude / sqrt(2))
            for lane in 0..<2 {
                let gain = expected[index][lane]
                if gain > 0 {
                    let wanted = reference + 20 * log10(Double(gain))
                    #expect(abs(levels[lane] - wanted) < 0.1,
                            "\(name) label \(label) output \(lane) read \(levels[lane]) dB, expected \(wanted)")
                } else {
                    #expect(levels[lane] < -90, "\(name) label \(label) leaked into output \(lane): \(levels[lane]) dB")
                }
            }
            if side(of: label).0 == .centre {
                #expect(abs(levels[0] - levels[1]) < 0.01, "\(name) centre is not symmetric")
                let lufs = [referenceToneLUFS(decoded, weights: [1, 0], frames: window),
                            referenceToneLUFS(decoded, weights: [0, 1], frames: window)]
                #expect(abs(lufs[0] - lufs[1]) < 0.01)
            }
        }
    }
}

private func describedLayout(_ labels: [AudioChannelLabel]) throws -> AVAudioChannelLayout {
    var data = Data(count: AudioChannelLayoutLabels.byteCount(descriptions: labels.count))
    let made: AVAudioChannelLayout? = data.withUnsafeMutableBytes { raw in
        let layout = raw.baseAddress!.assumingMemoryBound(to: AudioChannelLayout.self)
        setLabels(labels, in: layout)
        return AVAudioChannelLayout(layout: layout)
    }
    return try #require(made)
}

// MARK: - Mono EQ (review item 3)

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
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func monoInspectorEQReachesTheDecodedExport() async throws {
    let directory = try scratch("LuttyMonoEQ")
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "mono", seconds: 1) { frame, _ in
        Float(0.05 * sin(2 * .pi * 1_250 * Double(frame) / 48_000))
    }
    var levels: [Double] = []
    for gain in [0.0, 6.0] {
        var grade = Grade()
        grade.audio.setEQGain(gain, for: .mid, channel: .left)
        let output = directory.appending(path: "mono-\(Int(gain)).mov")
        try await ProductionExport.run(source: source, grade: grade, destination: output, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: [:])
        let decoded = try await decodeAudio(output)
        #expect(decoded.channels == 1)
        levels.append(rmsDB(decoded.samples[24_000..<44_000]))
    }
    #expect(abs(levels[1] - levels[0] - 6) < 0.2, "mono Mid +6 dB delivered \(levels[1] - levels[0]) dB")
}

// MARK: - AAC calibration choices (review items 6 and 7)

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
}

/// A low-level tone exported with Normalize Loudness at three manual trims: the decoded AAC must move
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
    for trim in [0.0, -0.8, -6.0] {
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
    for (index, trim) in [0.0, -0.8, -6.0].enumerated() {
        #expect(abs(pcm[index] - pcm[0] - trim) < 0.05, "PCM trim \(trim) moved \(pcm[index] - pcm[0]) LU")
        #expect(abs(aac[index] - aac[0] - trim) < 0.2, "AAC trim \(trim) moved \(aac[index] - aac[0]) LU")
        #expect(abs(aac[index] - pcm[index]) < 0.3, "AAC read \(aac[index]) LUFS, PCM \(pcm[index]) LUFS at trim \(trim)")
    }
}
