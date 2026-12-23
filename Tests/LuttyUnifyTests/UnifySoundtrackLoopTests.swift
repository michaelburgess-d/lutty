@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

// MARK: Fixtures

private func photo(_ url: URL, level: UInt8) throws {
    try ImageTestFixture.writeSolidPNG(to: url, width: 64, height: 36, rgba: (level, 128, 255 - level, 255))
}

/// A decaying kick and click on every 120 BPM beat from 0.1 s.
private func click(_ time: Double) -> Float {
    guard time >= 0.1 else { return 0 }
    let phase = (time - 0.1).truncatingRemainder(dividingBy: 0.5)
    guard phase < 0.08 else { return 0 }
    return Float(exp(-phase * 60) * (0.3 * sin(2 * .pi * 70 * phase) + 0.15 * sin(2 * .pi * 2_500 * phase)))
}

/// A short 3 kHz tick on the same beat grid.
private func tick(_ time: Double) -> Float {
    guard time >= 0.1 else { return 0 }
    let phase = (time - 0.1).truncatingRemainder(dividingBy: 0.5)
    guard phase < 0.03 else { return 0 }
    return Float(0.15 * exp(-phase * 150) * sin(2 * .pi * 3_000 * phase))
}

/// Click onsets in interleaved stereo: the first 1 ms frame of first-difference energy that passes 5 % of the
/// loudest frame and 30 % of the loudest frame in the next 30 ms, at least 0.25 s after the previous onset.
/// The difference removes the low hum, and the local test skips any codec pre-echo before a transient.
private func clickOnsets(_ samples: [Float]) -> [Double] {
    let frames = samples.count / 2
    let hop = 48
    guard frames > hop + 1 else { return [] }
    let energy: [Double] = stride(from: 1, to: frames - hop, by: hop).map { start in
        var sum = 0.0
        for frame in start..<(start + hop) {
            let difference = Double(samples[frame * 2] - samples[(frame - 1) * 2])
            sum += difference * difference
        }
        return sum
    }
    let floor = (energy.max() ?? 0) * 0.05
    var onsets: [Double] = []
    var last = -Double.infinity
    for index in energy.indices where energy[index] > floor {
        let time = Double(1 + index * hop) / 48_000
        guard time - last > 0.25 else { continue }
        let local = energy[index..<min(energy.count, index + 30)].max() ?? 0
        guard energy[index] >= 0.3 * local else { continue }
        onsets.append(time)
        last = time
    }
    return onsets
}

// MARK: The loop

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifySoundtrackLoopsOnItsAudiblePeriodWhenPictureOutlastsSound() async throws {
    try await checkAudibleLoop(on: MediaReaderQueue("test.unify.loop"))
}

private func checkAudibleLoop(on queue: isolated MediaReaderQueue) async throws {
    // 145 529 samples at 44.1 kHz is not a whole number of 48 kHz frames, so rounding once per pass would drift.
    let uneven = try UnifySoundtrackLoop(period: CMTime(value: 145_529, timescale: 44_100))
    for pass in [0, 1, 2, 3, 7, 100, 1_000, 25_000] {
        let numerator = pass * 145_529 * 480
        let exact = (2 * numerator + 441) / (2 * 441)
        #expect(uneven.startFrame(ofPass: pass, rate: 48_000) == exact, "pass \(pass)")
    }
    let perPass = uneven.startFrame(ofPass: 1, rate: 48_000)
    #expect(1_000 * perPass != uneven.startFrame(ofPass: 1_000, rate: 48_000))
    #expect(try UnifySoundtrackLoop(period: CMTime(value: 167_580, timescale: 44_100)).startFrame(ofPass: 2, rate: 48_000)
        == 364_800)
    #expect(throws: LuttyError.self) { try UnifySoundtrackLoop(period: .zero) }
    #expect(throws: LuttyError.self) { try UnifySoundtrackLoop(period: .positiveInfinity) }

    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    // 120 BPM clicks from 0.1 s with a quiet 200 Hz hum at 44.1 kHz, ending at 3.8 s: off the 0.5 s click grid,
    // so the loop shifts the grid. A second, 48 kHz track starts late at 1.2 s and ends early at 3.4 s with
    // ticks on the same beats. The picture runs to 5 s, so the container outlasts the sound.
    let music = directory.appending(path: "off-grid.mov")
    try await writeMovie(music, videoSeconds: 5, sounds: [
        MovieSound(rate: 44_100, end: 3.8) { 0.05 * Float(sin(2 * .pi * 200 * $0)) + click($0) },
        MovieSound(start: 1.2, end: 3.4) { tick($0) },
    ])
    let asset = AVURLAsset(url: music)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let container = try await asset.load(.duration)
    try #require(tracks.count == 2)
    var trackEnds: [CMTime] = []
    for track in tracks { trackEnds.append(try await track.load(.timeRange).end) }
    let loop = try await UnifySoundtrackLoop(tracks: tracks, container: container)
    #expect(loop.period == trackEnds.max())
    #expect(abs(loop.period.seconds - 3.8) < 0.005)
    #expect(container.seconds > loop.period.seconds + 1)
    let period = loop.period.seconds

    var sources: [UnifySource] = []
    for index in 0..<5 {
        let url = directory.appending(path: "photo\(index).png")
        try photo(url, level: UInt8(50 + 40 * index))
        sources.append(UnifySource(url: url))
    }
    var options = draftOptions(.beatSync)
    options.fps = 24
    options.photoSeconds = 2
    options.audio.soundtrack = music
    options.audio.soundtrackVolume = 1
    options.audio.duck = false
    options.audio.fadeOutSeconds = 0.5

    // The CLI plans through `prepare`. The app validates, analyzes and plans in separate steps. Both must agree.
    let project = try await Unify.prepare(sources, options: options)
    try await Unify.validateSoundtrack(music)
    let analyzed = try await Unify.analyzeSoundtrack(music)
    let soundtrack = try #require(project.soundtrack)
    #expect(analyzed == soundtrack)
    let appPlan = try Unify.plan(items: project.items, options: options, soundtrack: analyzed)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    #expect(try encoder.encode(appPlan) == encoder.encode(project.plan))

    // Analysis reports the audible loop, not the container, and its beats stop inside it.
    #expect(soundtrack.duration == period)
    #expect(abs((soundtrack.tempo ?? 0) - 120) <= 2)
    try #require(!soundtrack.beats.isEmpty)
    #expect(soundtrack.beats.allSatisfy { $0 < period })
    let plan = project.plan.tiny
    try #require(plan.beatSynced)
    try #require(plan.duration > 2 * period + 0.6, "the plan must cross two loop joins")
    var grid: [Double] = []
    var pass = 0.0
    while (grid.last ?? 0) < plan.duration + 1 {
        grid += soundtrack.beats.map { $0 + pass * period }
        pass += 1
    }
    for segment in plan.segments.dropFirst() {
        #expect(grid.contains { abs($0 - segment.start) <= 0.5 / Double(options.fps) }, "cut at \(segment.start)")
    }

    // The exact render path: planned beats against the clicks decoded from the finished movie.
    let output = directory.appending(path: "loop.mp4")
    _ = try await Unify.render(sources: sources, plan: plan, options: options, to: output)
    let decoded = try await decodedStereo(output)
    let hop = Double(UnifyBeatTracker.hop) / UnifyBeatTracker.rate
    let onsets = clickOnsets(decoded)
    let window = 0.45...(plan.duration - options.audio.fadeOutSeconds - 0.1)
    let planned = grid.filter { window.contains($0) }
    try #require(planned.count >= 10 && onsets.count >= 10, "\(planned.count) beats, \(onsets.count) clicks")
    let deltas = planned.map { time in
        time - (onsets.min { abs($0 - time) < abs($1 - time) } ?? .infinity)
    }
    // Beat analysis reports a beat a fixed few milliseconds from the click; that offset must not change by loop.
    let bias = deltas.sorted()[deltas.count / 2]
    #expect(abs(bias) <= 0.035)
    for (time, delta) in zip(planned, deltas) {
        #expect(abs(delta - bias) <= hop, "planned beat \(time) s is \(delta - bias) s from its decoded click")
    }
    for onset in onsets where window.contains(onset) {
        // The analysis can omit a beat right at the start of a pass; any other click must be a planned beat.
        guard onset.truncatingRemainder(dividingBy: period) > 0.3 else { continue }
        #expect(grid.contains { abs($0 - bias - onset) <= hop }, "decoded click at \(onset) s is off the planned grid")
    }

    // Both seams in the mixer's own output: equal-power ramps on each side, silence at the join, and each pass
    // repeating the first sample for sample.
    let pcm = try await mixedPCM(sources, plan: plan, options: options)
    let fadeOutStart = Int(((plan.duration - options.audio.fadeOutSeconds) * 48_000).rounded(.down))
    try #require(pcm.count / 2 >= fadeOutStart)
    func peak(_ frames: Range<Int>) -> Float {
        frames.reduce(Float(0)) { max($0, abs(pcm[$1 * 2]), abs(pcm[$1 * 2 + 1])) }
    }
    for join in 1...2 {
        let frame = loop.startFrame(ofPass: join, rate: 48_000)
        try #require(frame + 1_440 < fadeOutStart)
        let before = peak((frame - 1_440)..<(frame - 960))
        let after = peak((frame + 960)..<(frame + 1_440))
        #expect(before > 0.03 && after > 0.03, "hum around join \(join): \(before), \(after)")
        #expect(peak((frame - 48)..<frame) < 0.2 * before, "no outgoing ramp before join \(join)")
        #expect(peak(frame..<(frame + 48)) < 0.2 * after, "no incoming ramp after join \(join)")
        #expect(abs(pcm[frame * 2]) < 1e-4 && abs(pcm[frame * 2 + 1]) < 1e-4)
        let span = 72_000..<110_000
        if frame + span.upperBound < fadeOutStart {
            let difference = span.reduce(Float(0)) { largest, offset in
                max(largest, abs(pcm[(frame + offset) * 2] - pcm[offset * 2]),
                    abs(pcm[(frame + offset) * 2 + 1] - pcm[offset * 2 + 1]))
            }
            #expect(difference < 1e-4, "pass \(join) differs from the first by \(difference)")
        }
    }

    // Where sound and container end together, the loop is the file's own duration, to the bit.
    let even = directory.appending(path: "even.wav")
    try writeWAV(even, seconds: 4, sample: click)
    let evenDuration = try await AVURLAsset(url: even).load(.duration).seconds
    let evenTrack = try await Unify.analyzeSoundtrack(even)
    #expect(evenTrack.duration.bitPattern == evenDuration.bitPattern)
}

// MARK: Validation

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifySoundtrackValidationRejectsFilesWithoutSoundAndStreamsThatFailAtOnce() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let music = directory.appending(path: "tone.wav")
    try writeWAV(music, seconds: 1) { 0.2 * Float(sin(2 * .pi * 440 * $0)) }
    let queue = MediaReaderQueue("test.unify.validation")
    try await Unify.validateSoundtrack(music, on: queue)

    func message(_ open: @escaping Unify.SoundtrackFirstBlock) async -> String? {
        do {
            try await Unify.validateSoundtrack(music, on: queue, open: open)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    let ended = "The soundtrack tone.wav contains no decoded audio."
    let failed = "Could not decode the audio in the soundtrack tone.wav."
    // The reader opens over the shared loop and then reports the end at once.
    #expect(await message({ _, tracks, loop in
        guard tracks.count == 1, loop.start == .zero, abs(loop.duration.seconds - 1) < 0.001 else {
            throw LuttyError.message("unexpected stream")
        }
        return { nil }
    }) == ended)
    #expect(await message({ _, _, _ in { [] } }) == ended)
    #expect(await message({ _, _, _ in { throw POSIXError(.EIO) } }) == failed)
    #expect(await message({ _, _, _ in throw POSIXError(.EIO) }) == failed)

    // A first-read error while cancellation is pending reports cancellation, not a bad soundtrack.
    let cancelled = Task {
        try await Unify.validateSoundtrack(music, on: queue, open: { _, _, _ in
            {
                withUnsafeCurrentTask { $0?.cancel() }
                throw POSIXError(.EIO)
            }
        })
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }

    // A file without sound is refused before anything is planned. Silent sound is still a soundtrack: it plans
    // with regular pacing and gives the reel an audio track.
    let still = directory.appending(path: "still.png")
    try photo(still, level: 128)
    let sources = [UnifySource(url: still), UnifySource(url: still)]
    let silentVideo = directory.appending(path: "silent.mp4")
    try await writeTestVideo(to: silentVideo)
    let picture = directory.appending(path: "cover.jpg")
    try Data("not really a jpeg".utf8).write(to: picture)
    let silence = directory.appending(path: "silence.wav")
    try writeWAV(silence, seconds: 3) { _ in 0 }
    try await Unify.validateSoundtrack(silence)
    await #expect(throws: LuttyError.self) { try await Unify.validateSoundtrack(silentVideo) }
    await #expect(throws: LuttyError.self) { try await Unify.validateSoundtrack(directory) }
    for style in [UnifyStyle.slideshow, .beatSync] {
        var options = draftOptions(style)
        for soundtrack in [silentVideo, picture] {
            options.audio.soundtrack = soundtrack
            await #expect(throws: LuttyError.self, "\(soundtrack.lastPathComponent) with \(style)") {
                try await Unify.prepare(sources, options: options)
            }
        }
        options.audio.soundtrack = silence
        let plan = try await Unify.prepare(sources, options: options).plan
        #expect(plan.hasAudio && !plan.beatSynced, "\(style)")
    }
}

// MARK: Clip audio with staggered native-rate tracks and an edited timeline

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func unifyStaggeredMixedRateClipKeepsEditedGapsAndCutsInActivityAndMix() async throws {
    try await checkStaggeredClip(on: MediaReaderQueue("test.unify.staggered"))
}

private func checkStaggeredClip(on queue: isolated MediaReaderQueue) async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The first audio track (44.1 kHz, 600 Hz) starts late at 0.7 s and ends early at 2.6 s. The second
    // (32 kHz, 2 kHz) runs for the whole 3 s clip.
    let movie = directory.appending(path: "staggered.mov")
    try await writeMovie(movie, videoSeconds: 3, sounds: [
        MovieSound(rate: 44_100, start: 0.7, end: 2.6) { 0.25 * Float(sin(2 * .pi * 600 * $0)) },
        MovieSound(rate: 32_000, end: 3) { 0.25 * Float(sin(2 * .pi * 2_000 * $0)) },
    ])
    // Ripple-delete 0.3–0.5 s, where only the second track sounds, and 2.0–2.2 s. Leave 1.0–1.4 s as a gap.
    var edits = TimelineEdits()
    for time in [0.3, 0.5, 1.0, 1.4, 2.0, 2.2] {
        let cut = edits.split(at: time, sourceDuration: 3)
        try #require(cut != nil, "split at \(time) s")
    }
    let sections = edits.segments(sourceDuration: 3)
    func section(at source: Double) throws -> UUID {
        try #require(sections.first { abs($0.sourceStart - source) < 1e-6 }).id
    }
    let gapID = try section(at: 1.0)
    let firstCut = try section(at: 0.3)
    let secondCut = try section(at: 2.0)
    edits.rippleDelete = false
    let gapped = edits.delete(segmentID: gapID, sourceDuration: 3)
    edits.rippleDelete = true
    let firstRemoved = edits.delete(segmentID: firstCut, sourceDuration: 3)
    let secondRemoved = edits.delete(segmentID: secondCut, sourceDuration: 3)
    try #require(gapped && firstRemoved && secondRemoved)
    #expect(abs(edits.duration(sourceDuration: 3) - 2.6) < 1e-9)
    var grade = Grade()
    grade.timeline = edits
    let clip = UnifySource(url: movie, grade: grade)

    // Edited time: second track alone to the cut at 0.3 s and on to 0.5 s, both to the gap at 0.8–1.2 s,
    // both across the cut at 1.8 s, then the second alone from 2.2 s.
    let items = try await Unify.analyze([clip])
    let item = try #require(items.first)
    #expect(abs((item.duration ?? 0) - 2.6) < 0.01)
    let activity = try #require(item.activity)
    try #require(activity.binSeconds == 0.05 && activity.levels.count >= 52)
    let single = 0.25 / sqrt(2.0)
    let both = 0.25
    let regions: [(ClosedRange<Double>, Double)] = [
        (0.05...0.25, single), (0.35...0.45, single), (0.55...0.75, both), (0.85...1.15, 0),
        (1.25...1.75, both), (1.85...2.15, both), (2.25...2.55, single),
    ]
    for (range, expected) in regions {
        for bin in Int((range.lowerBound / 0.05).rounded())..<Int((range.upperBound / 0.05).rounded()) {
            let actual = Double(activity.levels[bin])
            if expected == 0 {
                #expect(actual < 0.01, "bin \(bin) in the gap: \(actual)")
            } else {
                #expect(abs(actual - expected) < 0.15 * expected, "bin \(bin): \(actual), expected \(expected)")
            }
        }
    }

    let still = directory.appending(path: "still.png")
    try photo(still, level: 128)
    let sources = [UnifySource(url: still), clip, UnifySource(url: still)]
    var options = draftOptions(.noir)
    options.photoSeconds = 1
    options.transition = .cut
    options.audio.clipAudio = .keep
    options.audio.normalize = false
    options.audio.noiseReduction = 0
    let project = try await Unify.prepare(sources, options: options)
    let segment = try #require(project.plan.segments.first { $0.kind == .clip })
    try #require(segment.playsAudio)
    try #require(abs(segment.sourceStart ?? 1) < 1e-6 && abs((segment.sourceDuration ?? 0) - 2.6) < 0.01)
    let offset = segment.start

    // Decoded stereo in the mixer: the tones are where the edited timeline puts them, on both channels.
    let pcm = try await mixedPCM(sources, plan: project.plan, options: options)
    func tones(_ samples: [Float], loud: Double, quiet: Double) {
        for channel in 0..<2 {
            func tone(_ frequency: Double, _ from: Double, _ to: Double) -> Double {
                toneLevel(frequency, in: samples, channel: channel, from: offset + from, to: offset + to)
            }
            for (from, to) in [(0.05, 0.25), (0.33, 0.47), (2.25, 2.5)] {
                #expect(tone(2_000, from, to) > loud && tone(600, from, to) < quiet, "channel \(channel) \(from)–\(to) s")
            }
            for (from, to) in [(0.55, 0.75), (1.25, 1.75), (1.85, 2.15)] {
                #expect(tone(2_000, from, to) > loud && tone(600, from, to) > loud, "channel \(channel) \(from)–\(to) s")
            }
            #expect(tone(2_000, 0.85, 1.15) < quiet && tone(600, 0.85, 1.15) < quiet, "channel \(channel) gap")
        }
    }
    tones(pcm, loud: 0.18, quiet: 0.01)
    func peak(_ from: Double, _ to: Double) -> Float {
        let lower = Int(((offset + from) * 48_000).rounded())
        let upper = Int(((offset + to) * 48_000).rounded())
        return (lower..<upper).reduce(Float(0)) { max($0, abs(pcm[$1 * 2]), abs(pcm[$1 * 2 + 1])) }
    }
    // Each track ramps at its own cuts: the first join only the second track crosses, then one both cross.
    for join in [0.3, 1.8] {
        let steady = peak(join - 0.03, join - 0.015)
        #expect(steady > 0.2, "level before the cut at \(join) s: \(steady)")
        #expect(peak(join - 0.0005, join + 0.0005) < 0.3 * steady, "the cut at \(join) s is not ramped")
    }
    #expect(peak(0.82, 1.18) < 0.005, "sound in the edited gap")

    // The exact app and CLI render path, decoded from the finished movie.
    let output = directory.appending(path: "staggered.mp4")
    _ = try await Unify.render(sources: sources, plan: project.plan.tiny, options: options, to: output)
    tones(try await decodedStereo(output), loud: 0.15, quiet: 0.02)

    // An iPhone clip has the same sound twice, as four spatial channels and as stereo. Only the stereo (800 Hz) plays,
    // from an edited clip and from a soundtrack.
    let phone = directory.appending(path: "phone.mov")
    try await writeMovie(phone, videoSeconds: 2, sounds: [
        MovieSound(channels: 4, end: 2, pcm: true, sample: sine(3_000, 0.25)),
        MovieSound(channels: 2, end: 2, pcm: true, sample: sine(800, 0.25)),
    ])
    var cut = Grade()
    for time in [0.5, 1.0] {
        let made = cut.timeline.split(at: time, sourceDuration: 2)
        try #require(made != nil)
    }
    let middle = try #require(cut.timeline.segments(sourceDuration: 2).first { abs($0.sourceStart - 0.5) < 1e-6 })
    let removed = cut.timeline.delete(segmentID: middle.id, sourceDuration: 2)
    try #require(removed)
    func checkPhone(_ sources: [UnifySource], _ options: UnifyOptions, _ name: String) async throws {
        let plan = try await Unify.prepare(sources, options: options).plan
        let start = plan.segments.first { $0.kind == .clip }?.start ?? 0
        let output = directory.appending(path: "\(name).mp4")
        _ = try await Unify.render(sources: sources, plan: plan.tiny, options: options, to: output)
        for samples in [try await mixedPCM(sources, plan: plan, options: options), try await decodedStereo(output)] {
            #expect(toneLevel(800, in: samples, from: start + 0.6, to: start + 1.2) > 0.1, "\(name)")
            #expect(toneLevel(3_000, in: samples, from: start + 0.6, to: start + 1.2) < 0.01, "\(name)")
        }
    }
    let phoneClip = UnifySource(url: phone, grade: cut)
    let phoneActivity = try #require(try await Unify.analyze([phoneClip]).first?.activity)
    // macOS makes stereo 3 dB louder when it folds it to mono.
    #expect(abs(Double(phoneActivity.levels[20]) - single * sqrt(2)) < 0.01)
    try await checkPhone([phoneClip], options, "clip")
    var scored = options
    scored.audio.soundtrack = phone
    try await checkPhone([UnifySource(url: still), UnifySource(url: still)], scored, "soundtrack")

    // The beats and the first check read that one track too.
    let spatialBeat = directory.appending(path: "beat.mov")
    try await writeMovie(spatialBeat, videoSeconds: 0, sounds: [
        MovieSound(channels: 4, end: 6, pcm: true, sample: click), MovieSound(channels: 2, end: 6, pcm: true) { _ in 0 },
    ])
    #expect(try await Unify.analyzeSoundtrack(spatialBeat).beats.isEmpty)
    try await Unify.validateSoundtrack(spatialBeat, on: queue, open: { _, tracks, _ in
        guard tracks.count == 1 else { throw LuttyError.message("\(tracks.count) tracks") }
        return { [0] }
    })
}
