import Foundation
import Testing
@testable import LuttyCore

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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStylesHaveStableIdentifiersAndDefaultPacing() throws {
    #expect(UnifyStyle.allCases.count == 11)
    #expect(UnifyStyle.allCases.map(\.rawValue) == [
        "slideshow", "screensaver", "day-vibe", "night-vibe", "party-vibe", "cinematic", "memories", "noir",
        "highlights", "before-after", "beat-sync",
    ])
    for style in UnifyStyle.allCases where style != .highlights {
        let plan = try Unify.plan(items: photos(3), options: UnifyOptions(style: style))
        #expect(plan.segments.count == 3)
        #expect(near(plan.segments[1].duration, style.recipe.photoSeconds), "\(style)")
        #expect(plan.segments[1].transition == style.recipe.transition, "\(style)")
        #expect(plan.segments[0].transition == .fadeBlack && plan.segments[0].fadeIn > 0)
        #expect(plan.segments[2].fadeOut > 0)
        #expect(!style.title.isEmpty && !style.icon.isEmpty && style.detail.hasSuffix("."))
    }
    #expect(UnifyStyle.highlights.recipe.targetSeconds == 30)
    #expect(UnifyStyle.beatSync.recipe.beatSync && !UnifyStyle.beatSync.recipe.keepsClipAudio)
    #expect(UnifyStyle.beforeAfter.recipe.beforeAfter && UnifyStyle.beforeAfter.recipe.motion == .none)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyVibesMapBrightnessToLooks() throws {
    let items = [photo("bright", luma: 0.75), photo("dark", luma: 0.12), photo("dark2", luma: 0.1), photo("mid", luma: 0.4)]
    #expect(items.map(\.brightness) == [.bright, .dark, .dark, .mid])
    let night = try Unify.plan(items: items, options: UnifyOptions(style: .nightVibe)).segments
    #expect(night[0].look?.stockLook == .starkMono)
    #expect((night[0].look?.picture.exposure ?? 0) < 0 && (night[0].look?.picture.vignette ?? 0) > 0)
    let colour: Set<StockLook> = [.neonDusk, .orangeBlue]
    #expect(night[1].look?.stockLook.map(colour.contains) == true)
    #expect(night[1].look?.stockLook != night[2].look?.stockLook)
    #expect(night[1].grading == .vibe && night[1].lookTitle == night[1].look?.title)

    let day = try Unify.plan(items: items, options: UnifyOptions(style: .dayVibe)).segments
    #expect(day[1].look?.stockLook == .luminous && (day[1].look?.picture.exposure ?? 0) > 0)
    #expect(day[0].look?.stockLook == .warm && (day[0].look?.picture.highlights ?? 0) < 0)

    var weaker = UnifyOptions(style: .nightVibe)
    weaker.vibeStrength = 0.5
    let half = try Unify.plan(items: items, options: weaker).segments[0]
    #expect(near(half.look?.strength ?? 0, 0.5) && near(half.look?.picture.exposure ?? 0, (night[0].look?.picture.exposure ?? 0) / 2))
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterFallsBackForUneditedItems() throws {
    let items = [photo("edited", edited: true), photo("plain1"), photo("plain2"), clip("c", duration: 6, audio: true)]
    let plan = try Unify.plan(items: items, options: UnifyOptions(style: .beforeAfter))
    #expect(plan.segments.allSatisfy { $0.motion == nil })
    #expect(plan.segments.allSatisfy { $0.comparison != nil })
    let comparison = try #require(plan.segments[1].comparison)
    #expect(near(comparison.beforeEnd, 1.5) && near(comparison.wipeEnd, 2.75))
    #expect(comparison.wipe(at: 1) == 0 && comparison.wipe(at: 3) == 1 && near(comparison.wipe(at: 2.125), 0.5))
    #expect(plan.segments[0].grading == .edits)
    #expect(plan.segments[1].grading == .enhance && plan.segments[1].look?.stockLook == .richContrast)
    #expect(plan.warnings == ["3 items have no edits. Before / After shows an automatic enhancement for them."])

    var strict = UnifyOptions(style: .beforeAfter)
    strict.styling = .keepEdits
    let kept = try Unify.plan(items: items, options: strict)
    #expect(kept.segments.allSatisfy { $0.grading == .edits })
    #expect(kept.warnings == ["3 items have no edits, so Before / After shows no change for them."])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterComposesWithOtherVibes() throws {
    var options = UnifyOptions(style: .nightVibe)
    options.beforeAfter = true
    let plan = try Unify.plan(items: photos(3), options: options)
    #expect(plan.segments.allSatisfy { $0.motion == nil && $0.comparison != nil && $0.grading == .vibe })
    #expect(plan.warnings.isEmpty)
    #expect(try Unify.plan(items: photos(3), options: UnifyOptions(style: .nightVibe)).segments.allSatisfy { $0.motion != nil })
}

/// 120 BPM, deliberately not a whole number of beats long, so loops shift the grid.
private let soundtrack = UnifySoundtrack(duration: 9.9, tempo: 120, beats: (0..<20).map { 0.2 + 0.5 * Double($0) })

private func looped(_ track: UnifySoundtrack, until end: Double) -> [Double] {
    var grid: [Double] = []
    var loop = 0.0
    while grid.last ?? 0 < end + 1 {
        grid += track.beats.map { $0 + loop * track.duration }
        loop += 1
    }
    return grid
}

private func onGrid(_ time: Double, _ grid: [Double], fps: Int = 30) -> Bool {
    grid.contains { abs($0 - time) <= 0.5 / Double(fps) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeatSyncPutsEveryBoundaryOnTheBeatGrid() throws {
    var options = UnifyOptions(style: .beatSync)
    options.title = UnifyCard(title: "Go", seconds: 2)
    let items = photos(6) + [clip("c", duration: 3.3)] + photos(3)
    let plan = try Unify.plan(items: items, options: options, soundtrack: soundtrack)
    #expect(plan.beatSynced && plan.tempo == 120 && plan.warnings.isEmpty)
    #expect(plan.duration > soundtrack.duration)
    let grid = looped(soundtrack, until: plan.duration)
    for segment in plan.segments.dropFirst() {
        #expect(onGrid(segment.start, grid), "segment \(segment.index) starts at \(segment.start)")
    }
    #expect(onGrid(plan.segments[0].end, grid))
    #expect(onGrid(plan.segments.last?.end ?? 0, grid))
    // Photos are nominally 2 s, four beats at 120 BPM; a span across the loop point is 0.1 s shorter.
    let photoSegments = plan.segments.filter { $0.kind == .photo }
    #expect(photoSegments.allSatisfy { $0.beats == 4 })
    #expect(photoSegments.allSatisfy { near($0.duration, 2, 0.11) })
    // The 3.3 s clip snaps down to six beats.
    let clipSegment = try #require(plan.segments.first { $0.kind == .clip })
    #expect(clipSegment.beats == 6 && near(clipSegment.duration, 3) && near(clipSegment.sourceDuration ?? 0, 3))
    #expect(near(clipSegment.sourceStart ?? -1, 0.15))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeatSyncChoosesNearestBeatCountAndWorksWithAnyVibe() throws {
    var options = UnifyOptions(style: .slideshow)
    options.beatSync = true
    options.photoSeconds = 1.6
    options.transitionSeconds = 0.4
    let plan = try Unify.plan(items: photos(8), options: options, soundtrack: soundtrack)
    #expect(plan.beatSynced)
    let grid = looped(soundtrack, until: plan.duration)
    for segment in plan.segments.dropFirst() {
        // The visible boundary of a dissolve is its midpoint.
        #expect(onGrid(segment.start + segment.overlapIn / 2, grid))
        #expect(segment.overlapIn > 0)
    }
    // A 1.6 s photo with 0.2 s shared on each side has a 1.2 s slot: two beats (1.0 s) beats three (1.5 s).
    #expect(plan.segments[3].beats == 2)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeatSyncFallsBackWithAWarning() throws {
    let missing = try Unify.plan(items: photos(3), options: UnifyOptions(style: .beatSync))
    #expect(!missing.beatSynced && missing.warnings == ["Beat Sync needs a soundtrack. Using regular pacing."])
    #expect(near(missing.segments[1].duration, 2))
    let flat = try Unify.plan(items: photos(3), options: UnifyOptions(style: .beatSync),
                              soundtrack: UnifySoundtrack(duration: 30))
    #expect(!flat.beatSynced && flat.warnings == ["No steady beat was found in the soundtrack. Using regular pacing."])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyWarnsAboutSilentClipsAndRejectsEmptyInput() throws {
    let plan = try Unify.plan(items: [clip("a", duration: 3), clip("b", duration: 3, audio: true)], options: UnifyOptions())
    #expect(plan.warnings == ["1 clip has no audio."])
    #expect(plan.hasAudio && plan.segments[1].playsAudio && !plan.segments[0].playsAudio)
    #expect(plan.segments[1].audio?.noiseReduction == 0.25)
    var muted = UnifyOptions()
    muted.audio.clipAudio = .mute
    #expect(try !Unify.plan(items: [clip("b", duration: 3, audio: true)], options: muted).hasAudio)
    #expect(throws: LuttyError.self) { try Unify.plan(items: [], options: UnifyOptions()) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyOptionsDecodePartialJSONAndRejectBadInput() throws {
    let decoder = JSONDecoder()
    let partial = try decoder.decode(UnifyOptions.self, from: Data(#"{"style":"night-vibe","photoSeconds":3}"#.utf8))
    var expected = UnifyOptions(style: .nightVibe)
    expected.photoSeconds = 3
    #expect(partial == expected)
    #expect(try decoder.decode(UnifyOptions.self, from: Data("{}".utf8)) == UnifyOptions())

    let nested = try decoder.decode(UnifyOptions.self, from: Data("""
        {"audio":{"soundtrack":"/music/song.m4a","duck":false},"trim":{"mode":"fixed","startSeconds":1},
         "title":{"title":"Hi"},"canvas":"portrait-4x5","beforeAfter":true,"beatSync":false}
        """.utf8))
    #expect(nested.audio.soundtrack?.path == "/music/song.m4a" && !nested.audio.duck && nested.audio.soundtrackVolume == 0.8)
    #expect(nested.trim.mode == .fixed && nested.trim.endSeconds == 0 && nested.title?.seconds == 3)
    #expect(nested.canvas.size == CGSize(width: 1080, height: 1350) && nested.beforeAfter == true && nested.beatSync == false)
    let roundTrip = try decoder.decode(UnifyOptions.self, from: JSONEncoder().encode(nested))
    #expect(roundTrip == nested)

    func message(_ json: String) -> String? {
        do {
            _ = try decoder.decode(UnifyOptions.self, from: Data(json.utf8))
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    #expect(message(#"{"photoSecs":3}"#)?.contains("photoSecs") == true)
    #expect(message(#"{"audio":{"volume":1}}"#)?.contains("volume") == true)
    #expect(message(#"{"style":"disco"}"#)?.contains("night-vibe") == true)
    #expect(message(#"{"photoSeconds":"three"}"#)?.contains("photoSeconds") == true)

    var invalid = UnifyOptions()
    invalid.photoSeconds = 0.1
    #expect(throws: LuttyError.self) { try invalid.validate() }
    invalid = UnifyOptions()
    invalid.fps = 29
    #expect(throws: LuttyError.self) { try Unify.plan(items: photos(1), options: invalid) }
    invalid = UnifyOptions()
    invalid.title = UnifyCard(title: " ")
    #expect(throws: LuttyError.self) { try invalid.validate() }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPlanRoundTripsThroughJSON() throws {
    var options = UnifyOptions(style: .memories)
    options.title = UnifyCard(title: "Trip")
    options.captions = .name
    options.beforeAfter = true
    let items = [photo("one", luma: 0.2), clip("two", duration: 12, audio: true, activity: activity(duration: 12, loud: 3...9))]
    let plan = try Unify.plan(items: items, options: options)
    #expect(plan.segments[1].caption == "one")
    let decoded = try JSONDecoder().decode(UnifyPlan.self, from: JSONEncoder().encode(plan))
    #expect(decoded == plan)
    let item = try JSONDecoder().decode(UnifyItem.self, from: JSONEncoder().encode(items[1]))
    #expect(item == items[1] && near(item.soundStart ?? 0, 3) && near(item.soundEnd ?? 0, 9))
    #expect(try Unify.plan(items: items, options: options) == plan)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyMotionStaysDeterministicAndInsideThePicture() throws {
    let plan = try Unify.plan(items: photos(4), options: UnifyOptions(style: .slideshow))
    let motions = plan.segments.compactMap(\.motion)
    #expect(motions.count == 4 && motions[0].startZoom < motions[0].endZoom && motions[1].startZoom > motions[1].endZoom)
    let start = motions[0].state(at: 0, duration: 5)
    let end = motions[0].state(at: 5, duration: 5)
    #expect(near(start.zoom, motions[0].startZoom) && near(end.zoom, motions[0].endZoom))
    #expect(motions.allSatisfy { $0.startZoom >= 1 && $0.endZoom <= UnifyCompositor.maximumZoom })
    let punch = try #require(motionPath(.punch))
    #expect(near(punch.state(at: 0.45, duration: 2).zoom, punch.endZoom))
}

private func motionPath(_ kind: UnifyMotion) -> UnifyPlan.Motion? {
    var options = UnifyOptions()
    options.motion = kind
    return try? Unify.plan(items: photos(1), options: options).segments[0].motion
}
