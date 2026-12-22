import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify
import LuttyWorkflow

private func photo(_ name: String, luma: Double = 0.45, date: Date? = nil, edited: Bool = false) -> UnifyItem {
    UnifyItem(url: URL(fileURLWithPath: "/media/\(name).jpg"), kind: .photo, width: 4000, height: 3000,
              meanLuma: luma, captureDate: date, hasEdits: edited)
}

private func clip(_ name: String, duration: Double, audio: Bool = false, activity: UnifyActivity? = nil) -> UnifyItem {
    UnifyItem(url: URL(fileURLWithPath: "/media/\(name).mov"), kind: .clip, width: 1920, height: 1080,
              duration: duration, fps: 30, hasAudio: audio, activity: activity)
}

private func photos(_ count: Int) -> [UnifyItem] { (0..<count).map { photo("p\($0)") } }

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

/// Activity with silence except `loud` (seconds) at 0.5 RMS.
private func activity(duration: Double, loud: ClosedRange<Double>) -> UnifyActivity {
    let bin = 0.05
    let levels = (0..<Int(duration / bin)).map { index -> Float in
        let time = Double(index) * bin
        return loud.contains(time) && time + bin <= loud.upperBound + 1e-9 ? 0.5 : 0.0005
    }
    return UnifyActivity(binSeconds: bin, levels: levels)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyOverlapArithmeticDependsOnTransition() throws {
    var options = UnifyOptions(style: .slideshow)
    let dissolve = try Unify.plan(items: photos(3), options: options)
    #expect(dissolve.segments.map(\.start).enumerated().allSatisfy { near($1, [0, 4.2, 8.4][$0]) })
    #expect(near(dissolve.duration, 13.4, 0.02))
    #expect(dissolve.frameCount == Int((13.4 * 30).rounded()))
    for index in 1..<3 {
        let previous = dissolve.segments[index - 1]
        #expect(near(dissolve.segments[index].start, previous.start + previous.duration - 0.8))
    }

    options.transition = .cut
    let cut = try Unify.plan(items: photos(3), options: options)
    #expect(near(cut.duration, 15, 0.02) && cut.segments[1].transitionSeconds == 0)

    options.transition = .fadeBlack
    options.transitionSeconds = 1
    let fade = try Unify.plan(items: photos(3), options: options)
    #expect(near(fade.duration, 15, 0.02))
    #expect(near(fade.segments[0].fadeOut, 0.5) && near(fade.segments[1].fadeIn, 0.5) && near(fade.segments[1].fadeOut, 0.5))
    #expect(near(fade.segments[1].start, 5))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyClampsTransitionsOnShortSegments() throws {
    var options = UnifyOptions(style: .slideshow)
    options.photoSeconds = 1
    options.transitionSeconds = 2
    let plan = try Unify.plan(items: photos(3), options: options)
    #expect(near(plan.segments[1].transitionSeconds, 0.4))
    #expect(near(plan.segments[1].start, 0.6))
    #expect(plan.segments[0].fadeIn <= 0.4 + 1e-9)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyOrdersByDateAndShufflesDeterministically() throws {
    let day = 86_400.0
    let items = [
        photo("c", date: Date(timeIntervalSince1970: 3 * day)), photo("none1"),
        photo("a", date: Date(timeIntervalSince1970: day)), photo("none2"),
        photo("b", date: Date(timeIntervalSince1970: 2 * day)),
    ]
    var options = UnifyOptions()
    options.order = .date
    #expect(try Unify.plan(items: items, options: options).segments.compactMap(\.item) == [2, 4, 0, 1, 3])

    options.order = .shuffle
    options.seed = 7
    let many = photos(10)
    let first = try Unify.plan(items: many, options: options).segments.compactMap(\.item)
    let again = try Unify.plan(items: many, options: options).segments.compactMap(\.item)
    #expect(first == again && first != Array(0..<10) && Set(first) == Set(0..<10))
    options.seed = 8
    #expect(try Unify.plan(items: many, options: options).segments.compactMap(\.item) != first)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyFixedTrimNeverLeavesLessThanOneSecond() throws {
    var options = UnifyOptions()
    options.trim = .init(mode: .fixed, startSeconds: 2, endSeconds: 3)
    let long = try Unify.plan(items: [clip("long", duration: 10)], options: options).segments[0]
    #expect(near(long.sourceStart ?? -1, 2) && near(long.sourceDuration ?? -1, 5) && near(long.duration, 5))

    options.trim = .init(mode: .fixed, startSeconds: 2, endSeconds: 2)
    let short = try Unify.plan(items: [clip("short", duration: 2)], options: options).segments[0]
    #expect(near(short.sourceStart ?? -1, 0.5) && near(short.duration, 1))
    let tiny = try Unify.plan(items: [clip("tiny", duration: 0.8)], options: options).segments[0]
    #expect(near(tiny.sourceStart ?? -1, 0) && near(tiny.duration, 0.8))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyAudioTrimRemovesSilence() throws {
    let envelope = activity(duration: 8, loud: 2...6)
    #expect(envelope.soundRange.map { near($0.lowerBound, 2) && near($0.upperBound, 6) } == true)
    var options = UnifyOptions()
    options.trim = .init(mode: .audio)
    let segment = try Unify.plan(items: [clip("talk", duration: 8, audio: true, activity: envelope)],
                                 options: options).segments[0]
    #expect(near(segment.sourceStart ?? -1, 1.85) && near(segment.duration, 4.3))
    let silent = try Unify.plan(items: [clip("mute", duration: 8)], options: options).segments[0]
    #expect(near(silent.sourceStart ?? -1, 0) && near(silent.duration, 8))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyCapsClipsAtTheLoudestOrCentredWindow() throws {
    var options = UnifyOptions()
    options.maxClipSeconds = 4
    let loud = try Unify.plan(items: [clip("loud", duration: 20, audio: true, activity: activity(duration: 20, loud: 12...16))],
                              options: options).segments[0]
    #expect(near(loud.sourceStart ?? -1, 12, 0.051) && near(loud.duration, 4))
    let quiet = try Unify.plan(items: [clip("quiet", duration: 20)], options: options).segments[0]
    #expect(near(quiet.sourceStart ?? -1, 8))
    options.fullClips = true
    #expect(near(try Unify.plan(items: [clip("full", duration: 20)], options: options).segments[0].duration, 20))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyFitsTargetLengthAndWarnsWhenUnreachable() throws {
    var options = UnifyOptions()
    options.targetSeconds = 30
    let plan = try Unify.plan(items: photos(10) + [clip("c", duration: 30, audio: true)], options: options)
    #expect(abs(plan.duration - 30) < 0.7)
    #expect(plan.warnings.isEmpty)
    #expect(plan.segments.allSatisfy { $0.kind != .photo || $0.duration >= 0.8 - 1e-9 })

    options.targetSeconds = 600
    let short = try Unify.plan(items: photos(1), options: options)
    #expect(short.warnings.contains { $0.contains("cannot be reached") })

    let highlights = try Unify.plan(items: photos(40), options: UnifyOptions(style: .highlights))
    #expect(abs(highlights.duration - 30) < 0.7)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyAddsTitleAndEndCards() throws {
    var options = UnifyOptions(style: .cinematic)
    options.title = UnifyCard(title: "Summer", subtitle: "2026", seconds: 4, background: .picture)
    options.endCard = UnifyCard(title: "The End")
    let plan = try Unify.plan(items: photos(2), options: options)
    #expect(plan.segments.map(\.kind) == [.title, .photo, .photo, .end])
    #expect(plan.segments[0].duration == 4 && plan.segments[0].backdropItem == 0 && plan.segments[0].item == nil)
    #expect(plan.segments[3].duration == 3 && plan.segments[3].backdropItem == nil)
    #expect(plan.segments[0].card?.subtitle == "2026" && plan.letterbox)

    options.canvas = .portrait1080
    #expect(try !Unify.plan(items: photos(1), options: options).letterbox)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyKeepEditsUsesBaseGrades() throws {
    var options = UnifyOptions(style: .nightVibe)
    options.styling = .keepEdits
    let plan = try Unify.plan(items: [photo("a", edited: true), photo("b")], options: options)
    #expect(plan.segments.allSatisfy { $0.grading == .edits && $0.look == nil })
    #expect(plan.segments[0].lookTitle == "Your Edits")
    #expect(plan.warnings.isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPicturesAddVibeDeltasOnTopOfBaseAdjustments() {
    var grade = Grade()
    grade.picture.exposure = 3.8
    grade.picture.vignette = 0.2
    grade.styleLayers = [StyleLayerDecision()]
    var segment = try? Unify.plan(items: [photo("bright", luma: 0.8)], options: UnifyOptions(style: .nightVibe)).segments[0]
    segment?.look?.picture.exposure = 1
    let result = segment.map(grade.unify)
    #expect(result?.picture.exposure == 4)
    #expect(near(result?.picture.vignette ?? 0, 0.2 + (segment?.look?.picture.vignette ?? 0)))
    #expect(result?.look?.stockLook == .starkMono && result?.styleLayers.isEmpty == true)
    #expect(grade.unifyBefore.look == nil && grade.unifyBefore.picture == PictureAdjustments())
}

/// 120 BPM, deliberately not a whole number of beats long, so loops shift the grid.
private let soundtrack = UnifySoundtrack(duration: 9.9, tempo: 120, beats: (0..<20).map { 0.2 + 0.5 * Double($0) })

// MARK: Before / After timing and posters

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterRevealFitsBetweenTransitionsOnShortShots() throws {
    let items = [photo("a"), clip("short", duration: 1), photo("b", edited: true), clip("c", duration: 3), photo("d")]
    for transition in UnifyTransition.allCases {
        for seconds in [1.0, 1.6, 2.5, 5.0] {
            var options = UnifyOptions(style: .beforeAfter)
            options.transition = transition
            options.photoSeconds = seconds
            options.maxClipSeconds = seconds
            options.title = UnifyCard(title: "Trip")
            let plan = try Unify.plan(items: items, options: options)
            for segment in plan.segments where segment.item != nil {
                let context = "\(transition) \(seconds) s segment \(segment.index)"
                let comparison = try #require(segment.comparison, "\(context)")
                let span = plan.clearSpan(of: segment.index)
                let visible = span.upperBound - span.lowerBound
                // The original holds on its own after the incoming transition, and the wipe ends before the outgoing one.
                #expect(comparison.beforeEnd >= span.lowerBound + min(UnifyPlan.Comparison.minimumBeforeHold, visible * 0.3) - 1e-9,
                        "\(context)")
                #expect(comparison.beforeEnd >= span.lowerBound + visible * 0.3 - 1e-9, "\(context)")
                #expect(comparison.wipeEnd > comparison.beforeEnd || visible == 0, "\(context)")
                #expect(comparison.wipeEnd <= span.upperBound - visible * 0.3 + 1e-9, "\(context)")
                #expect(comparison.wipe(at: span.lowerBound) == 0 || visible == 0, "\(context)")
                #expect(comparison.wipe(at: span.upperBound) == 1 || visible == 0, "\(context)")
                // The poster is the segment's own finished picture, clear of both transitions.
                let poster = plan.posterTime(for: segment.index)
                #expect(poster >= segment.start + comparison.wipeEnd - 1e-9 || visible == 0, "\(context)")
                #expect(poster >= segment.start + span.lowerBound - 1e-9 && poster <= segment.start + span.upperBound + 1e-9,
                        "\(context)")
                #expect(plan.activeSegments(at: poster).map(\.index) == [segment.index], "\(context)")
            }
        }
    }
}

// MARK: Picture deltas, frame rates and commits

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyVibesScaleAndAddEveryToneControl() throws {
    var delta = PictureAdjustments()
    delta.blackPoint = 0.2
    delta.vibrance = 0.4
    delta.tint = -0.3
    delta.definition = 0.6
    delta.sharpness = 0.5
    let half = delta.scaled(by: 0.5)
    #expect(near(half.blackPoint, 0.1) && near(half.vibrance, 0.2) && near(half.tint, -0.15) && near(half.definition, 0.3))
    #expect(half.sharpness == 0.5)
    var base = PictureAdjustments()
    base.definition = 0.7
    base.tint = -0.9
    base.vibrance = 0.1
    let sum = base.adding(delta)
    #expect(sum.definition == 1 && sum.tint == -1 && near(sum.vibrance, 0.5) && near(sum.blackPoint, 0.2))
    #expect(sum.sharpness == 0, "Sharpness stays the item's own")
    base.definition = 0
    #expect(base.adding({ var negative = PictureAdjustments(); negative.definition = -0.5; return negative }()).definition == 0)

    var segment = try Unify.plan(items: photos(1), options: UnifyOptions(style: .highlights)).segments[0]
    segment.look?.picture = delta
    var grade = Grade()
    grade.picture.vibrance = 0.2
    #expect(near(grade.unify(segment).picture.vibrance, 0.6))
}

// MARK: Plan 68 — Template overrides, starter templates, orientation mismatch & item issues

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPrepareCollectingIssuesIsolatesPerFileReadErrors() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "LuttyUnifyIssues-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGNoIBEwjGoY1TB8NQAAJYSAEGy7FvQAAAAASUVORK5CYII="
    let pngData = try #require(Data(base64Encoded: pngBase64))
    let goodURL = dir.appending(path: "good.png")
    let badURL = dir.appending(path: "corrupt.jpg")
    try pngData.write(to: goodURL)
    try Data("not-a-valid-jpeg".utf8).write(to: badURL)

    let project = try await Unify.prepareCollectingIssues(
        [UnifySource(url: goodURL), UnifySource(url: badURL)],
        options: UnifyOptions()
    )
    #expect(project.items.count == 1)
    #expect(project.items[0].url == goodURL)
    #expect(project.plan.itemIssues.count == 1)
    #expect(project.plan.itemIssues[0].file == "corrupt.jpg")
    #expect(!project.plan.itemIssues[0].readError.isEmpty)

    // Throws when zero readable items remain.
    await #expect(throws: LuttyError.self) {
        _ = try await Unify.prepareCollectingIssues([UnifySource(url: badURL)], options: UnifyOptions())
    }
}
