@preconcurrency import AVFoundation
import CoreImage
import Foundation
import Testing
import LuttyTestSupport
@testable import LuttyCore
@testable import LuttyUnify

// Unify must look and sound like the rest of Lutty: the same geometry, log decoding, loudness and limiting
// as the editor and production export, plus the acceptance behaviour of each style.

private let repository = repositoryRoot

private func pixel(_ image: CIImage, x: Double, y: Double, engine: GradeEngine) -> [Float] {
    var value = [Float](repeating: 0, count: 4)
    let point = CGRect(x: (image.extent.width * x).rounded(.down), y: (image.extent.height * y).rounded(.down),
                       width: 1, height: 1)
    value.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16, bounds: point, format: .RGBAf,
                              colorSpace: GradeEngine.rec709)
    }
    return Array(value.prefix(3))
}

/// The brightest pixel along a horizontal line through the frame.
private func rowMaximum(_ image: CIImage, y: Double, engine: GradeEngine) -> Float {
    let width = Int(image.extent.width)
    var row = [Float](repeating: 0, count: width * 4)
    row.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 16,
                              bounds: CGRect(x: 0, y: (image.extent.height * y).rounded(.down), width: CGFloat(width), height: 1),
                              format: .RGBAf, colorSpace: GradeEngine.rec709)
    }
    return stride(from: 0, to: row.count, by: 4).map { min(row[$0], row[$0 + 1], row[$0 + 2]) }.max() ?? 0
}

private func luma(_ rgb: [Float]) -> Float { 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2] }

private func chroma(_ rgb: [Float]) -> Float { (rgb.max() ?? 0) - (rgb.min() ?? 0) }

/// The loudest frame within 0.1 s of `second` in interleaved 48 kHz stereo.
private func loudestFrame(in samples: [Float], near second: Double) throws -> Int {
    let window = Int((second - 0.1) * 48_000)..<Int((second + 0.1) * 48_000)
    return try #require(window.max { abs(samples[$0 * 2]) < abs(samples[$1 * 2]) })
}

// MARK: Picture parity

/// The comparison wipes from the original to the finished grade. Edits that place the picture stay on both sides, so it
/// never jumps.
@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterStaysAlignedThroughTheWipeOnARotatedPicture() async throws {
    var edited = Grade()
    edited.input = .slog3Cine
    edited.rendering = .punchy
    edited.crop = .custom
    edited.customCropRatio = 1.25
    edited.geometry.quarterTurns = 1
    edited.geometry.straighten = 4
    edited.geometry.rawLensCorrection = true
    edited.look = Cube(stock: .warm)
    edited.picture.contrast = 0.4
    edited.autoMode = .auto
    edited.textOverlays = [TextOverlay(kind: .text)]
    let before = edited.unifyBefore
    #expect(before.look == nil && before.picture == PictureAdjustments() && before.textOverlays.isEmpty)
    #expect(before.styleLayers.isEmpty && before.autoMode == .off && before.autoAdjustment == nil)
    #expect(before.input == .slog3Cine && before.rendering == .punchy && before.geometry == edited.geometry)
    #expect(before.customCropRatio == 1.25 && before.timeline == edited.timeline)
    let source = CGRect(x: 0, y: 0, width: 6_000, height: 4_000)
    #expect(before.cropBounds(in: source) == edited.cropBounds(in: source))

    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "bands.png")
    // Dark orange at the bottom, light orange at the top; a quarter turn makes the bands vertical.
    try writeBands(url, [(0.25, 0.1, 0.02), (1, 0.7, 0.2)])
    var grade = Grade()
    grade.geometry.quarterTurns = 1
    grade.look = Cube(stock: .starkMono)
    let sources = [UnifySource(url: url, grade: grade)]
    let options = draftOptions(.beforeAfter)
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments[0].grading == .edits && plan.warnings.isEmpty)
    let comparison = try #require(plan.segments[0].comparison)
    let engine = GradeEngine()
    // The finished, black and white picture arrives from the left.
    for (time, leftIsFinished, rightIsFinished) in [
        (comparison.beforeEnd * 0.8, false, false), ((comparison.beforeEnd + comparison.wipeEnd) / 2, true, false),
        (comparison.wipeEnd + 0.4, true, true),
    ] {
        let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
        let left = pixel(frame, x: 0.2, y: 0.5, engine: engine)
        let right = pixel(frame, x: 0.8, y: 0.5, engine: engine)
        for (color, isFinished) in [(left, leftIsFinished), (right, rightIsFinished)] {
            #expect(isFinished ? chroma(color) < 0.03 : chroma(color) > 0.1, "at \(time): \(left) \(right)")
        }
        let top = luma(pixel(frame, x: 0.2, y: 0.7, engine: engine))
        let bottom = luma(pixel(frame, x: 0.2, y: 0.3, engine: engine))
        // Both sides show the turned picture: the bands run left to right, never top to bottom.
        #expect(abs(luma(left) - luma(right)) > 0.3, "at \(time): left \(left) right \(right)")
        #expect(abs(top - bottom) < 0.05, "at \(time): top \(top) bottom \(bottom)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyDissolveBlendsNeighbouringSegments() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let red = directory.appending(path: "red.png")
    let blue = directory.appending(path: "blue.png")
    try writeBands(red, [(1, 0, 0)])
    try writeBands(blue, [(0, 0, 1)])
    let sources = [UnifySource(url: red), UnifySource(url: blue)]
    var options = draftOptions(.slideshow)
    options.styling = .keepEdits
    options.motion = UnifyMotion.none
    options.photoSeconds = 2
    options.transitionSeconds = 0.8
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let engine = GradeEngine()
    let middle = plan.segments[1].start + 0.4
    let blend = pixel(try await Unify.frame(sources: sources, plan: plan, options: options, at: middle, engine: engine),
                      x: 0.5, y: 0.5, engine: engine)
    let before = pixel(try await Unify.frame(sources: sources, plan: plan, options: options, at: 1, engine: engine),
                      x: 0.5, y: 0.5, engine: engine)
    let after = pixel(try await Unify.frame(sources: sources, plan: plan, options: options, at: 2.5, engine: engine),
                      x: 0.5, y: 0.5, engine: engine)
    #expect(before[0] > 0.9 && before[2] < 0.1 && after[2] > 0.9 && after[0] < 0.1)
    #expect(abs(blend[0] - 0.5) < 0.12 && abs(blend[2] - 0.5) < 0.12, "\(blend) \(before) \(after)")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyShowsQuarterTurnedClipsUpright() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The encoded picture is red, green over blue, yellow. `corners` is what a viewer should see, top row first.
    let turns: [(label: String, transform: CGAffineTransform, corners: [[Bool]])] = [
        ("90", CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0),
         [[false, false, true], [true, false, false], [true, true, false], [false, true, false]]),
        ("270", CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 64),
         [[false, true, false], [true, true, false], [true, false, false], [false, false, true]]),
    ]
    let engine = GradeEngine()
    for turn in turns {
        let url = directory.appending(path: "turn-\(turn.label).mov")
        try await writeTestVideo(to: url, frameCount: 15, transform: turn.transform, colorForPixel: { _, x, y in
            switch (x < 32, y < 18) {
            case (true, true): (230, 26, 26)
            case (false, true): (26, 204, 26)
            case (true, false): (26, 26, 230)
            case (false, false): (204, 204, 26)
            }
        })
        let sources = [UnifySource(url: url, grade: Grade())]
        var options = draftOptions(.slideshow)
        options.framing = .fit
        options.styling = .keepEdits
        options.transition = .cut
        let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
        let frame = try await Unify.frame(sources: sources, plan: plan, options: options, at: 0.1, engine: engine)
        // The portrait picture fills the middle of the square canvas.
        let samples = [(0.35, 0.75), (0.65, 0.75), (0.35, 0.25), (0.65, 0.25)].map { x, y in
            pixel(frame, x: x, y: y, engine: engine)
        }
        // The opening fade is half done here, so a lit channel reads about 0.4 and a dark one 0.05.
        #expect(samples.map { $0.map { $0 > 0.25 } } == turn.corners, "\(turn.label): \(samples)")
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyDecodesLimitedRangeLogClipsLikeTheirFullRangeTwin() async throws {
    let full = repository.appending(path: "Samples/Media/SLog3-Cine-MovingChart.mp4")
    let limited = repository.appending(path: "Samples/Fixtures/SLog3-Cine-MovingChart-TV.mp4")
    for sample in [full, limited] { try #require(FileManager.default.isReadableFile(atPath: sample.path)) }
    let clip = try await UnifyClip(limited, timeline: TimelineEdits())
    #expect(clip.pixelSettings[kCVPixelBufferPixelFormatTypeKey as String]?.uint32Value
        == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)

    var grade = Grade()
    grade.input = .slog3Cine
    grade.rendering = .neutral
    grade.autoMode = .off
    var options = UnifyOptions(style: .slideshow)
    options.draft = true
    options.framing = .fit
    options.styling = .keepEdits
    options.transition = .cut
    options.maxClipSeconds = 3
    let engine = GradeEngine()
    func frame(_ url: URL) async throws -> CIImage {
        let sources = [UnifySource(url: url, grade: grade)]
        let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
        return try await Unify.frame(sources: sources, plan: plan, options: options, at: 1.5, engine: engine)
    }
    let reference = try await frame(full)
    let candidate = try await frame(limited)
    // The chart's top row of neutral patches.
    for x in [53.0, 160, 266, 373, 480, 586] {
        let expected = pixel(reference, x: x / 640, y: 300 / 360, engine: engine)
        let actual = pixel(candidate, x: x / 640, y: 300 / 360, engine: engine)
        #expect(zip(expected, actual).allSatisfy { abs($0 - $1) < 0.02 }, "patch at \(x): \(expected) vs \(actual)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyCardsAppearAtTheirPlannedTimes() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "green.png")
    try writeBands(url, [(0.1, 0.8, 0.2)])
    var options = draftOptions(.slideshow)
    options.styling = .keepEdits
    options.motion = UnifyMotion.none
    options.transition = .cut
    options.photoSeconds = 2
    options.title = UnifyCard(title: "HELLO", seconds: 2)
    options.endCard = UnifyCard(title: "THE END", seconds: 2)
    let sources = [UnifySource(url: url)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments.map(\.kind) == [.title, .photo, .end])
    #expect(plan.segments.map(\.start) == [0, 2, 4] && abs(plan.duration - 6) < 1e-9)
    let engine = GradeEngine()
    func frame(_ time: Double) async throws -> CIImage {
        try await Unify.frame(sources: sources, plan: plan, options: options, at: time, engine: engine)
    }
    // Text cards are white on black: their middle line carries white text and the corners stay black.
    for time in [1.2, 5.2] {
        let card = try await frame(time)
        #expect(rowMaximum(card, y: 0.5, engine: engine) > 0.6, "no card text at \(time)")
        #expect((pixel(card, x: 0.05, y: 0.05, engine: engine).max() ?? 1) < 0.02)
    }
    // The photo between them fills the frame with green, and the reel opens from black.
    let photo = pixel(try await frame(3), x: 0.5, y: 0.5, engine: engine)
    #expect(photo[1] > 0.5 && photo[0] < 0.3, "\(photo)")
    #expect(rowMaximum(try await frame(0.02), y: 0.5, engine: engine) < 0.05)

    // A card can use the picture next to it as its backdrop. Cinematic adds bars, except on a portrait canvas.
    options = UnifyOptions(style: .cinematic)
    options.title = UnifyCard(title: "Summer", subtitle: "2026", seconds: 4, background: .picture)
    options.endCard = UnifyCard(title: "The End")
    let items = [UnifyItem(url: url, kind: .photo, width: 4_000, height: 3_000)]
    let cinematic = try Unify.plan(items: items, options: options)
    try #require(cinematic.segments.map(\.kind) == [.title, .photo, .end])
    let (opening, ending) = (cinematic.segments[0], cinematic.segments[2])
    #expect(opening.duration == 4 && opening.backdropItem == 0 && opening.item == nil && opening.card?.subtitle == "2026")
    #expect(ending.duration == 3 && ending.backdropItem == nil && cinematic.letterbox)
    options.canvas = .portrait1080
    #expect(try !Unify.plan(items: items, options: options).letterbox)
}

// MARK: Audio parity

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyNormalizesClipsAndKeepsTheUserGainOnTop() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let quiet = directory.appending(path: "quiet.mov")
    let loud = directory.appending(path: "loud.mov")
    try await writeMovie(quiet, videoSeconds: 1.2, sounds: [MovieSound(channels: 2, end: 1.2, sample: sine(1_000, 0.04))])
    try await writeMovie(loud, videoSeconds: 1.2, sounds: [MovieSound(channels: 2, end: 1.2, sample: sine(1_000, 0.5))])
    var quieter = Grade()
    quieter.audio.gainDB = -6
    var options = draftOptions(.slideshow)
    options.transition = .cut
    options.audio.noiseReduction = 0
    let sources = [UnifySource(url: quiet), UnifySource(url: loud), UnifySource(url: loud, grade: quieter)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    #expect(plan.segments.allSatisfy { $0.playsAudio })
    let samples = try await mixedPCM(sources, plan: plan, options: options)
    let levels = plan.segments.map { toneLevel(1_000, in: samples, from: $0.start + 0.3, to: $0.end - 0.3) }
    // Very different sources land at the same loudness; the user's −6 dB stays on top of that.
    #expect(levels[0] > 0.05 && abs(levels[0] / levels[1] - 1) < 0.1, "\(levels)")
    #expect(abs(levels[2] / levels[1] - 0.5) < 0.06, "\(levels)")
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyLimitersHoldTheCeilingWithoutShiftingTheSound() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try writeBands(photo, [(0.4, 0.5, 0.6)])
    // A full-scale tone, then a single click at exactly 2 s.
    let music = directory.appending(path: "music.wav")
    try writeWAV(music, seconds: 3) { time in
        if time < 1.5 { return Float(sin(2 * .pi * 200 * time)) }
        return abs(time - 2) < 0.5 / 48_000 ? 0.5 : 0
    }
    var options = draftOptions(.slideshow)
    options.photoSeconds = 3
    options.audio.soundtrack = music
    options.audio.soundtrackVolume = 1
    options.audio.fadeOutSeconds = 0
    let sources = [UnifySource(url: photo)]
    let plan = try Unify.plan(items: try await Unify.analyze(sources), options: options)
    let samples = try await mixedPCM(sources, plan: plan, options: options)
    let ceiling = Float(AudioLoudnessMeter.limiterCeilingLinear) + 1e-4
    #expect(samples.allSatisfy { abs($0) <= ceiling })
    #expect(toneLevel(200, in: samples, from: 0.6, to: 1.4) > 0.8)
    // The look-ahead delay is compensated: the click lands on its own sample.
    #expect(abs(try loudestFrame(in: samples, near: 2) - 96_000) <= 1)

    // So does a click in a clip's own sound, through the clip's limiter.
    let clip = directory.appending(path: "click.mov")
    try await writeMovie(clip, videoSeconds: 2, sounds: [
        MovieSound(channels: 2, end: 2, pcm: true) { abs($0 - 1) < 0.5 / 48_000 ? 0.5 : 0 },
    ])
    options = draftOptions(.slideshow)
    options.transition = .cut
    options.audio.normalize = false
    options.audio.noiseReduction = 0
    var louder = Grade()
    louder.audio.gainDB = 3
    let clips = [UnifySource(url: clip, grade: louder)]
    let clipPlan = try Unify.plan(items: try await Unify.analyze(clips), options: options)
    #expect(clipPlan.segments[0].playsAudio && clipPlan.segments[0].start == 0)
    let clipSamples = try await mixedPCM(clips, plan: clipPlan, options: options)
    let loudest = try loudestFrame(in: clipSamples, near: 1)
    #expect(abs(loudest - 48_000) <= 1, "click at frame \(loudest)")
    #expect(abs(clipSamples[loudest * 2] - 0.5 * Float(pow(10, 3.0 / 20))) < 0.02)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyMixesClipAudioUnderADuckedSoundtrack() async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appending(path: "photo.png")
    try writeBands(photo, [(0.4, 0.5, 0.6)])
    let talking = directory.appending(path: "talking.mov")
    let speechTone: @Sendable (Double) -> Float = { time in
        let envelope = 0.05 + 0.95 * 0.5 * (1.0 - cos(2.0 * .pi * 4.0 * time))
        return Float(0.35 * envelope * sin(2.0 * .pi * 1_000 * time))
    }
    try await writeMovie(talking, videoSeconds: 1.8, sounds: [MovieSound(channels: 2, end: 1.8, sample: speechTone)])
    let music = directory.appending(path: "music.wav")
    try writeWAV(music, seconds: 1, sample: sine(220, 0.3))
    // The clip's second shot is 12 dB down. Nothing is cut.
    var talkingGrade = Grade()
    let second = talkingGrade.timeline.split(at: 0.9, sourceDuration: 1.8)
    let quiet = talkingGrade.timeline.setShotVolume(segmentID: try #require(second), gainDB: -12,
                                                    sourceDuration: CMTime(value: 18, timescale: 10))
    #expect(quiet)
    let sources = [UnifySource(url: photo), UnifySource(url: talking, grade: talkingGrade)]
    var options = draftOptions(.slideshow)
    options.photoSeconds = 1.5
    options.transition = .cut
    options.audio.soundtrack = music
    options.audio.fadeOutSeconds = 0.3
    let plan = try await Unify.prepare(sources, options: options).plan.tiny
    try #require(plan.segments.map(\.start) == [0, 1.5] && plan.segments[1].playsAudio)
    #expect(plan.segments[1].speechRanges?.isEmpty == false)
    let output = directory.appending(path: "mix.mp4")
    #expect(try await Unify.render(sources: sources, plan: plan, options: options, to: output).hasAudio)
    let asset = AVURLAsset(url: output)
    let video = try await asset.loadTracks(withMediaType: .video).first?.load(.timeRange).duration.seconds
    let audio = try await asset.loadTracks(withMediaType: .audio).first?.load(.timeRange).duration.seconds
    #expect(abs(try #require(audio) - plan.duration) < 0.05)
    #expect(abs(try #require(video) - plan.duration) <= 1.0 / 30 + 1e-6)

    // The soundtrack loops past its first second and drops by 9.5 dB while the speech plays.
    let samples = try await decodedStereo(output)
    #expect(samples.allSatisfy { abs($0) <= 1 })
    let musicAlone = toneLevel(220, in: samples, from: 0.5, to: 1.3)
    let musicUnderClip = toneLevel(220, in: samples, from: 2.1, to: 2.9)
    #expect(musicAlone > 0.1)
    #expect(toneLevel(1_000, in: samples, from: 2.1, to: 2.9) > 0.05)
    #expect(musicUnderClip < musicAlone * 0.5 && musicUnderClip > musicAlone * 0.15, "\(musicUnderClip) of \(musicAlone)")
    #expect(toneLevel(1_000, in: samples, from: 0.5, to: 1.3) < 0.01)
    let split = 1.5 + 0.9 - (plan.segments[1].sourceStart ?? 0)
    let drop = toneLevel(1_000, in: samples, from: split + 0.1, to: split + 0.4)
        / toneLevel(1_000, in: samples, from: split - 0.4, to: split - 0.1)
    #expect(abs(drop - pow(10, -12.0 / 20)) < 0.03, "The second shot is at \(drop) of the first")

    // Speech with a 0.25 s breath (< 0.45 s hold) and a 1.2 s pause (> hold + release):
    // music stays ducked across the breath, recovers in the long pause, is identical after a seek
    // and across chunk sizes, and stays bit-identical when ducking is off.
    let dialogue = directory.appending(path: "dialogue.mov")
    try await writeMovie(dialogue, videoSeconds: 4.0, sounds: [
        MovieSound(channels: 2, end: 4.0, pcm: true) { time in
            if time < 1.0 || (time >= 1.25 && time < 2.0) || time >= 3.2 {
                return speechTone(time)
            }
            return 0
        },
    ])
    var dialogueOptions = draftOptions(.slideshow)
    dialogueOptions.transition = .cut
    dialogueOptions.fullClips = true
    dialogueOptions.audio.soundtrack = music
    dialogueOptions.audio.soundtrackVolume = 0.6
    dialogueOptions.audio.normalize = false
    dialogueOptions.audio.noiseReduction = 0
    dialogueOptions.audio.fadeOutSeconds = 0
    let dialogueSources = [UnifySource(url: dialogue)]
    let dialoguePlan = try await Unify.prepare(dialogueSources, options: dialogueOptions).plan.tiny
    let exportPCM = try await mixedPCM(dialogueSources, plan: dialoguePlan, options: dialogueOptions)
    let duckedInSpeech = toneLevel(220, in: exportPCM, from: 0.65, to: 0.95)
    let duckedInBreath = toneLevel(220, in: exportPCM, from: 1.05, to: 1.20)
    let recoveredInPause = toneLevel(220, in: exportPCM, from: 2.96, to: 3.06)
    let duckedAgain = toneLevel(220, in: exportPCM, from: 3.35, to: 3.85)
    #expect(recoveredInPause > 0.12)
    #expect(duckedInSpeech < recoveredInPause * 0.45 && duckedInSpeech > recoveredInPause * 0.25)
    #expect(duckedInBreath < recoveredInPause * 0.45 && duckedInBreath > recoveredInPause * 0.25)
    #expect(duckedAgain < recoveredInPause * 0.45 && duckedAgain > recoveredInPause * 0.25)

    // Chunk-size invariance on the speech-driven mixer.
    let smallChunkMixer = try await UnifyAudioMixer(sources: dialogueSources, plan: dialoguePlan, options: dialogueOptions, progress: nil)
    var smallChunkPCM: [Float] = []
    while let chunk = try smallChunkMixer.next(maxFrames: 257) { smallChunkPCM += chunk }
    #expect(smallChunkPCM == exportPCM)

    // Live seek parity during hold and pause recovery (both with non-zero mixer start frames).
    let dialogueReel = try UnifyLiveReel(sources: dialogueSources, plan: dialoguePlan, options: dialogueOptions,
                                         revisions: [Data([1])], engine: GradeEngine())
    for start in [2.15, 2.96] {
        let live = try await liveMix(dialogueReel, from: start)
        let wanted = Int(start * UnifyAudioMixer.rate) * 2
        try #require(live.first > 0 && live.first * 2 <= wanted && live.first * 2 + live.samples.count == exportPCM.count)
        let played = live.samples[(wanted - live.first * 2)...]
        let diff = zip(played, exportPCM[wanted...]).map { abs($0 - $1) }.max() ?? 1
        #expect(diff < 2e-3, "seek at \(start) s differed by \(diff)")
    }

    // Steady non-speech tone does not trigger ducking once analyzed.
    let steady = directory.appending(path: "steady.mov")
    try await writeMovie(steady, videoSeconds: 1.5, sounds: [MovieSound(channels: 2, end: 1.5, pcm: true, sample: sine(1_000, 0.2))])
    let steadySources = [UnifySource(url: steady)]
    let steadyPlan = try await Unify.prepare(steadySources, options: dialogueOptions).plan.tiny
    #expect(steadyPlan.segments[0].speechRanges == [])
    let steadyDuckedOn = try await mixedPCM(steadySources, plan: steadyPlan, options: dialogueOptions)
    var noDuckOptions = dialogueOptions
    noDuckOptions.audio.duck = false
    let steadyDuckedOff = try await mixedPCM(steadySources, plan: steadyPlan, options: noDuckOptions)
    #expect(steadyDuckedOn == steadyDuckedOff)

    // Without a soundtrack or with ducking off, Unify skips speech measurement.
    var noMusicOptions = dialogueOptions
    noMusicOptions.audio.soundtrack = nil
    let noMusicProject = try await Unify.prepare(dialogueSources, options: noMusicOptions)
    #expect(noMusicProject.items.first?.speechRanges == nil)
    #expect(noMusicProject.plan.segments.first?.speechRanges == nil)
    let duckOffProject = try await Unify.prepare(dialogueSources, options: noDuckOptions)
    #expect(duckOffProject.items.first?.speechRanges == nil)
    #expect(duckOffProject.plan.segments.first?.speechRanges == nil)
}

// MARK: Live playback

/// Three copies of a clip over a looping soundtrack, joined by a dissolve and a cut, then 1.4 seconds of music alone.
private func soundReel(in folder: URL) async throws -> (sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions) {
    let video = folder.appending(path: "clip.mov")
    try await writeMovie(video, videoSeconds: 1, sounds: [
        MovieSound(channels: 2, end: 1, pcm: true, sample: sine(440, 0.15)),
    ])
    let music = folder.appending(path: "music.wav")
    try writeWAV(music, seconds: 1, sample: sine(200, 0.08))
    var options = draftOptions(.slideshow)
    options.fps = 30
    options.audio.soundtrack = music
    options.audio.clipAudio = .keep
    options.audio.noiseReduction = 0
    options.audio.fadeOutSeconds = 0.3
    let item = UnifyItem(url: video, kind: .clip, width: 64, height: 36, duration: 1, fps: 30, hasAudio: true)
    var plan = try Unify.plan(items: [item, item, item, item], options: options)
    for index in plan.segments.indices {
        plan.segments[index].item = 0
        plan.segments[index].start = [0, 0.8, 1.8, 2.8][index]
        plan.segments[index].duration = [1, 1, 1, 1.4][index]
        plan.segments[index].sourceStart = 0
        plan.segments[index].sourceDuration = 1
    }
    plan.segments[1].transition = .dissolve
    plan.segments[1].transitionSeconds = 0.2
    for index in [2, 3] {
        plan.segments[index].transition = .cut
        plan.segments[index].transitionSeconds = 0
    }
    plan.segments[3].playsAudio = false
    plan.frameCount = 126
    plan.duration = 4.2
    return ([UnifySource(url: video)], plan, options)
}

private func liveMix(_ reel: UnifyLiveReel, from seconds: Double) async throws -> (first: Int, samples: [Float]) {
    let configuration = reel.configuration
    let mixer = try await UnifyAudioMixer(live: configuration.sources, plan: configuration.plan,
                                          options: configuration.options, from: seconds)
    let levels = UnifyLiveLevels()
    let first = mixer.position
    var samples: [Float] = []
    while true {
        for segment in mixer.unopenedVoices(before: mixer.position + UnifyAudioMixer.chunkFrames) {
            let source = configuration.sources[try #require(segment.item)]
            let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
            mixer.openVoice(segment, clip: clip, gain: try await levels.gain(of: segment, in: reel))
        }
        guard let chunk = try mixer.next() else { return (first, samples) }
        samples += chunk
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyLiveSoundIsTheExportsFromAnyStart() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (sources, plan, options) = try await soundReel(in: folder)
    let export = try await mixedPCM(sources, plan: plan, options: options)
    let reel = try UnifyLiveReel(sources: sources, plan: plan, options: options, revisions: [Data([1])],
                                 engine: GradeEngine())
    let whole = try await liveMix(reel, from: 0)
    #expect(whole.first == 0 && whole.samples == export)

    // A live mix begins a second ahead of its start: here inside the dissolve, in the clip after it, and once the
    // clips are over, while the music is still coming back up.
    for start in [1.9, 2.5, 3.8] {
        let live = try await liveMix(reel, from: start)
        let wanted = Int(start * UnifyAudioMixer.rate) * 2
        try #require(live.first > 0 && live.first * 2 <= wanted && live.first * 2 + live.samples.count == export.count)
        let played = live.samples[(wanted - live.first * 2)...]
        let difference = zip(played, export[wanted...]).map { abs($0 - $1) }.max() ?? 1
        #expect(difference < 2e-3, "from \(start) s the sound is off by \(difference)")
        #expect(played.contains { abs($0) > 0.05 })
    }
}

/// A reel of `count` one-second photos in different colours.
private func photoReel(_ count: Int, in folder: URL) throws -> UnifyLiveReel {
    var options = draftOptions(.slideshow)
    options.fps = 30
    options.photoSeconds = 1
    options.transition = .cut
    var sources: [UnifySource] = []
    for index in 0..<count {
        let url = folder.appending(path: "photo-\(index).png")
        try writeBands(url, width: 64, height: 36, [(Double(index % 2), 0.5, 0.2), (0.1, 0.4, 0.9)])
        sources.append(UnifySource(url: url))
    }
    let items = sources.map { UnifyItem(url: $0.url, kind: .photo, width: 64, height: 36) }
    return try UnifyLiveReel(sources: sources, plan: Unify.plan(items: items, options: options), options: options,
                             revisions: (0..<count).map { Data([UInt8($0)]) }, engine: GradeEngine())
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyLivePicturesMatchTheRendererWithAndWithoutTheirCache() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try await checkLivePictures(photoReel(2, in: folder), on: MediaReaderQueue("test.unify.live"))
}

private func checkLivePictures(_ reel: UnifyLiveReel, on queue: isolated MediaReaderQueue) async throws {
    let plan = reel.plan
    #expect(plan.width == 540 && plan.height == 540)
    let pool = try UnifyLiveRun.pool(width: plan.width, height: plan.height)
    func bytes(_ frame: Int, _ compositor: UnifyCompositor, on queue: isolated MediaReaderQueue) async throws -> Data {
        try await compositor.prepare(at: Double(frame) / Double(plan.fps), on: queue)
        let sample = try UnifyLiveRun.picture(compositor, frame: frame, from: pool)
        #expect(sample.presentationTimeStamp == CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(plan.fps)))
        let buffer = try #require(sample.imageBuffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var data = Data()
        for row in 0..<plan.height { data.append(Data(bytes: base + row * stride, count: plan.width * 4)) }
        return data
    }
    let store = UnifyPhotoCache.Store()
    let plain = UnifyCompositor(configuration: reel.configuration)
    let filling = UnifyCompositor(configuration: reel.configuration)
    filling.photos = UnifyPhotoCache(store, for: reel)
    let cached = UnifyCompositor(configuration: reel.configuration)
    cached.photos = UnifyPhotoCache(store, for: reel)
    let last = plan.frameCount - 5
    for frame in [12, last] {
        let expected = try await bytes(frame, plain, on: queue)
        let first = try await bytes(frame, filling, on: queue)
        let again = try await bytes(frame, cached, on: queue)
        #expect(first == expected)
        #expect(again == expected)
    }
    let photo = try #require(plan.segments.first)
    let key = try #require(filling.photos?.key(for: photo, item: 0, in: filling))
    #expect(cached.photos?.picture(for: key) != nil)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyLiveRunSkipsLatePicturesAndNeverSound() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let reel = try photoReel(2, in: folder)
    let middle = reel.plan.duration / 2
    let run = UnifyLiveRun(reel, from: 0, rate: 1)
    // A clock already halfway: pictures before it would be late.
    run.follow { middle }
    run.begin(photos: UnifyPhotoCache.Store(), levels: UnifyLiveLevels())
    defer { run.cancel() }
    var pictures: [Double] = []
    var heard = 0.0
    while !(run.pictures.hasEnded && run.pictures.count == 0 && run.sounds.hasEnded && run.sounds.count == 0) {
        try Task.checkCancellation()
        try #require(run.failure == nil)
        while let picture = run.pictures.pop() { pictures.append(picture.time) }
        while let sound = run.sounds.pop() {
            #expect(abs(sound.start - heard) < 1e-9)
            heard = sound.end
        }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(abs(heard - reel.plan.duration) < 1e-4)
    let firstPicture = try #require(pictures.first)
    #expect(firstPicture >= middle - 1e-6)
    #expect(pictures == pictures.sorted() && Set(pictures).count == pictures.count)
    let counts = run.takeCounts()
    #expect(counts.drawn == pictures.count && counts.drawn + counts.skipped == reel.plan.frameCount)

    // A producer waits while its queue is full, and is let go when the queue is closed.
    let queue = UnifyLiveQueue<Int>(capacity: 2)
    queue.append(1)
    queue.append(2)
    let waiting = Task {
        await queue.waitForRoom()
        return queue.count
    }
    #expect(queue.pop(if: { $0 > 1 }) == nil)
    #expect(queue.pop() == 1)
    #expect(await waiting.value == 1)
    queue.append(3)
    let closing = Task { await queue.waitForRoom() }
    queue.close()
    await closing.value
    queue.append(4)
    #expect(queue.count == 0 && queue.pop() == nil)
}
