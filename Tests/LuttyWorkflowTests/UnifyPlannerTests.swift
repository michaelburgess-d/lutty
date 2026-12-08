import Foundation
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
    // 5 s with 0.5 s dissolves on both sides leaves 4 s clear: 1.2 s original after the dissolve, a 1 s wipe.
    #expect(near(comparison.beforeEnd, 1.7) && near(comparison.wipeEnd, 2.7))
    #expect(comparison.wipe(at: 1) == 0 && comparison.wipe(at: 3) == 1 && near(comparison.wipe(at: 2.2), 0.5))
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterHoldsLongerOnLongerShots() throws {
    var options = UnifyOptions(style: .beforeAfter)
    options.transition = .cut
    options.photoSeconds = 10
    let comparison = try #require(try Unify.plan(items: photos(3), options: options).segments[1].comparison)
    // Cuts leave the whole segment clear: 3 s of original, then the wipe at its 1.5 s cap.
    #expect(near(comparison.beforeEnd, 3) && near(comparison.wipeEnd, 4.5))
    let fitted = UnifyPlan.Comparison.fitted(duration: 1, clearIn: 0.4, clearOut: 0.6)
    #expect(fitted.beforeEnd >= 0.4 && fitted.wipeEnd <= 0.6 + 1e-9 && fitted.wipeEnd > fitted.beforeEnd)
    let empty = UnifyPlan.Comparison.fitted(duration: 1, clearIn: 0.7, clearOut: 0.3)
    #expect(near(empty.beforeEnd, 0.7) && near(empty.wipeEnd, 0.7) && empty.wipe(at: 0.69) == 0 && empty.wipe(at: 0.7) == 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPostersAvoidNeighbouringTransitions() throws {
    for style in [UnifyStyle.slideshow, .nightVibe, .partyVibe, .screensaver, .beatSync] {
        var options = UnifyOptions(style: style)
        options.audio.soundtrack = style == .beatSync ? URL(fileURLWithPath: "/media/click.wav") : nil
        options.title = UnifyCard(title: "Title")
        options.endCard = UnifyCard(title: "End")
        let items = [photo("a"), clip("b", duration: 1.2), photo("c"), clip("d", duration: 0.8), photo("e")]
        let plan = try Unify.plan(items: items, options: options, soundtrack: style == .beatSync ? soundtrack : nil)
        for segment in plan.segments {
            let poster = plan.posterTime(for: segment.index)
            let span = plan.clearSpan(of: segment.index)
            #expect(plan.activeSegments(at: poster).map(\.index) == [segment.index], "\(style) \(segment.index)")
            #expect(poster - segment.start >= span.lowerBound - 1e-9 && poster - segment.start <= span.upperBound + 1e-9,
                    "\(style) \(segment.index)")
            #expect(poster < plan.duration)
        }
    }
    #expect(try Unify.plan(items: photos(1), options: UnifyOptions()).posterTime(for: 7) == 0)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyReportsNominalFrameRates() {
    #expect(Unify.nominalFrameRate(29.999998) == 30)
    #expect(Unify.nominalFrameRate(30) == 30)
    #expect(Unify.nominalFrameRate(24.0004) == 24)
    #expect(Unify.nominalFrameRate(30_000.0 / 1_001) == 29.97)
    #expect(Unify.nominalFrameRate(24_000.0 / 1_001) == 23.976)
    #expect(Unify.nominalFrameRate(60_000.0 / 1_001) == 59.94)
    #expect(Unify.nominalFrameRate(12.5) == 12.5)
    #expect(Unify.nominalFrameRate(0) == 0 && Unify.nominalFrameRate(.nan) == 0 && Unify.nominalFrameRate(-30) == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyCommitsLabelChangesAndRoundTripForTheCLI() throws {
    let a = URL(fileURLWithPath: "/media/a.jpg")
    let b = URL(fileURLWithPath: "/media/b.mov")
    let c = URL(fileURLWithPath: "/media/c.jpg")
    var options = UnifyOptions(style: .nightVibe)
    options.draft = true
    let base = UnifyCommit(files: [a, b, a], options: options)
    #expect(base.files == [a, b] && base.options.draft == false)
    #expect(UnifyCommit(files: [b, a], options: options).label(from: base) == "Reorder Unify Media")
    #expect(UnifyCommit(files: [a, b, c], options: options).label(from: base) == "Add Unify Media")
    #expect(UnifyCommit(files: [b], options: options).label(from: base) == "Remove Unify Media")
    #expect(UnifyCommit(files: [c], options: options).label(from: base) == "Change Unify Media")
    var changed = options
    changed.style = .noir
    #expect(UnifyCommit(files: [a, b], options: changed).label(from: base) == "Choose Noir")
    changed = options
    changed.title = UnifyCard(title: "Hello")
    #expect(UnifyCommit(files: [a, b], options: changed).label(from: base) == "Edit Unify Cards")
    changed = options
    changed.audio.soundtrackVolume = 0.4
    #expect(UnifyCommit(files: [a, b], options: changed).label(from: base) == "Adjust Unify Audio")
    changed = options
    changed.beatSync = true
    #expect(UnifyCommit(files: [a, b], options: changed).label(from: base) == "Change Unify Overrides")
    changed = options
    changed.photoSeconds = 3
    #expect(UnifyCommit(files: [a, b], options: changed).label(from: base) == "Adjust Unify Options")

    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyUnifyCommit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    changed.audio.soundtrack = URL(fileURLWithPath: "/music/track.wav")
    let commit = UnifyCommit(files: [a, b], options: changed)
    try commit.write(to: directory)
    // files.json is a JSON array of paths, the form `--files-from` reads.
    let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: directory.appending(path: UnifyCommit.filesName)))
    #expect(paths == ["/media/a.jpg", "/media/b.mov"])
    #expect(try UnifyCommit.read(from: directory) == commit)
    try Data(#"{"style":"noir","audio":{"soundtrack":"music/song.wav"}}"#.utf8)
        .write(to: directory.appending(path: UnifyCommit.optionsName))
    let relative = try UnifyCommit.read(from: directory)
    #expect(relative.options.audio.soundtrack?.path == directory.appending(path: "music/song.wav").standardizedFileURL.path)
    let encoded = try JSONEncoder().encode(commit)
    #expect(try JSONDecoder().decode(UnifyCommit.self, from: encoded) == commit)
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(UnifyCommit.self, from: Data(#"{"files":["relative.jpg"]}"#.utf8))
    }
}

// MARK: Plan 68 — Template overrides, starter templates, orientation mismatch & item issues

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyOptionsTemplateOverrideSummariesAndReset() {
    var options = UnifyOptions(style: .slideshow)
    #expect(!options.hasTemplateOverrides)
    #expect(options.templateOverrideSummaries.isEmpty)

    // Matching the active template's recipe values does not count as an override.
    options.photoSeconds = 5
    options.maxClipSeconds = 12
    options.transition = .dissolve
    options.transitionSeconds = 0.8
    options.motion = .gentle
    options.beforeAfter = false
    options.beatSync = false
    options.audio.clipAudio = .keep
    options.audio.noiseReduction = 0.25
    #expect(!options.hasTemplateOverrides)
    #expect(options.usesStyleDefaults)
    #expect(options.templateOverrideSummaries.isEmpty)

    // Explicit overrides produce plain-English summaries comparing against template defaults.
    options.photoSeconds = 3
    options.maxClipSeconds = 6
    options.targetSeconds = 45
    options.transition = .cut
    options.motion = UnifyMotion.none
    options.styling = .keepEdits
    options.vibeStrength = 0.5
    options.beforeAfter = true
    options.beatSync = true
    options.audio.clipAudio = .mute
    options.audio.noiseReduction = 0.6
    // Non-template settings that must survive resetTemplateOverrides().
    options.title = UnifyCard(title: "Holiday", subtitle: "2026")
    options.endCard = UnifyCard(title: "Fin")
    options.audio.soundtrack = URL(fileURLWithPath: "/music/track.m4a")
    options.audio.soundtrackVolume = 0.6
    options.audio.normalize = false
    options.audio.duck = false
    options.audio.fadeOutSeconds = 4
    options.canvas = .portrait1080
    options.order = .date
    options.seed = 99
    options.fps = 60

    #expect(options.hasTemplateOverrides)
    #expect(!options.usesStyleDefaults)
    let summaries = options.templateOverrideSummaries
    #expect(summaries.contains("Photo duration 3 s (template: 5 s)"))
    #expect(summaries.contains("Longest file 6 s (template: 12 s)"))
    #expect(summaries.contains("Target length 45 s (template: None)"))
    #expect(summaries.contains("Transition: Cut (template: Dissolve)"))
    #expect(summaries.contains("Motion: None (template: Gentle Ken Burns)"))
    #expect(summaries.contains("Grading: Keep each file's edits (template: Template grading)"))
    #expect(summaries.contains("Grading strength 50% (template: 100%)"))
    #expect(summaries.contains("Before / After: On (template: Off)"))
    #expect(summaries.contains("Beat Sync: On (template: Off)"))
    #expect(summaries.contains("File audio: Mute (template: Keep)"))
    #expect(summaries.contains("Noise reduction 60% (template: 25%)"))

    // withStyleDefaults() shares the exact same 12-field reset semantics as resetTemplateOverrides().
    let viaWithStyleDefaults = options.withStyleDefaults()
    options.resetTemplateOverrides()
    #expect(options == viaWithStyleDefaults)
    #expect(!options.hasTemplateOverrides)
    #expect(options.usesStyleDefaults)
    #expect(options.templateOverrideSummaries.isEmpty)
    #expect(options.photoSeconds == nil && options.maxClipSeconds == nil && options.targetSeconds == nil)
    #expect(options.transition == nil && options.transitionSeconds == nil && options.motion == nil)
    #expect(options.styling == .vibe && options.vibeStrength == 1.0)
    #expect(options.beforeAfter == nil && options.beatSync == nil)
    #expect(options.audio.clipAudio == .style && options.audio.noiseReduction == nil)
    // Preserved fields.
    #expect(options.title == UnifyCard(title: "Holiday", subtitle: "2026"))
    #expect(options.endCard == UnifyCard(title: "Fin"))
    #expect(options.audio.soundtrack?.path == "/music/track.m4a" && options.audio.soundtrackVolume == 0.6)
    #expect(!options.audio.normalize && !options.audio.duck && options.audio.fadeOutSeconds == 4)
    #expect(options.canvas == .portrait1080)
    #expect(options.order == .date && options.seed == 99 && options.fps == 60)

    // Transition length is reported when effective transition is not .cut.
    var dissolveLength = UnifyOptions(style: .slideshow)
    dissolveLength.transitionSeconds = 0.4
    #expect(dissolveLength.templateOverrideSummaries == ["Transition length 0.4 s (template: 0.8 s)"])

    // Highlights carries a 30 s default target length.
    var highlights = UnifyOptions(style: .highlights)
    highlights.targetSeconds = 30
    #expect(!highlights.hasTemplateOverrides)
    highlights.targetSeconds = 60
    #expect(highlights.templateOverrideSummaries == ["Target length 60 s (template: 30 s)"])
}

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

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStyleStarterAndGridTemplatesKeepLegacyStyles() throws {
    #expect(UnifyStyle.starterTemplates == [.slideshow, .cinematic, .memories, .highlights])
    #expect(!UnifyStyle.gridTemplates.contains(.beforeAfter))
    #expect(!UnifyStyle.gridTemplates.contains(.beatSync))
    #expect(UnifyStyle.gridTemplates.count == UnifyStyle.allCases.count - 2)
    #expect(UnifyStyle.starterTemplates.allSatisfy { UnifyStyle.gridTemplates.contains($0) })

    // Backward-compatible CLI raw values and planning continue to work identically.
    let beforeAfter = try #require(UnifyStyle(rawValue: "before-after"))
    let beatSync = try #require(UnifyStyle(rawValue: "beat-sync"))
    #expect(beforeAfter == .beforeAfter && beatSync == .beatSync)
    let baPlan = try Unify.plan(items: photos(2), options: UnifyOptions(style: beforeAfter))
    #expect(baPlan.style == .beforeAfter && baPlan.segments.allSatisfy { $0.comparison != nil })
    let bsPlan = try Unify.plan(items: photos(2), options: UnifyOptions(style: beatSync), soundtrack: soundtrack)
    #expect(bsPlan.style == .beatSync && bsPlan.beatSynced)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyOrientationMismatchDetectsStrictMajority() {
    func sizedPhoto(_ name: String, width: Int, height: Int) -> UnifyItem {
        UnifyItem(url: URL(fileURLWithPath: "/media/\(name).jpg"), kind: .photo, width: width, height: height)
    }
    let portrait = [sizedPhoto("p1", width: 1080, height: 1920), sizedPhoto("p2", width: 1080, height: 1920)]
    let landscape = [sizedPhoto("l1", width: 1920, height: 1080), sizedPhoto("l2", width: 1920, height: 1080)]

    // Strict majority of >= 2 portrait items on a landscape canvas suggests Portrait 1080p (Instagram Reel 9:16).
    let twoPortrait = UnifyPlan.orientationMismatch(items: portrait, canvas: .landscape1080)
    #expect(twoPortrait?.mismatchedCount == 2 && twoPortrait?.totalCount == 2 && twoPortrait?.suggestedCanvas == .portrait1080)
    let majorityPortrait = Unify.orientationMismatch(items: portrait + [landscape[0]], canvas: .landscape4K)
    #expect(majorityPortrait?.mismatchedCount == 2 && majorityPortrait?.totalCount == 3 && majorityPortrait?.suggestedCanvas == .portrait1080)

    // Strict majority of >= 2 landscape items on a portrait canvas suggests Landscape 1080p.
    let majorityLandscape = UnifyPlan.orientationMismatch(items: landscape + [portrait[0]], canvas: .portrait1080)
    #expect(majorityLandscape?.mismatchedCount == 2 && majorityLandscape?.totalCount == 3 && majorityLandscape?.suggestedCanvas == .landscape1080)
    let onFourByFive = UnifyPlan.orientationMismatch(items: landscape, canvas: .portrait4x5)
    #expect(onFourByFive?.mismatchedCount == 2 && onFourByFive?.totalCount == 2 && onFourByFive?.suggestedCanvas == .landscape1080)

    // Single item, ties, square canvas, or matching orientation do not trigger a mismatch.
    #expect(UnifyPlan.orientationMismatch(items: [portrait[0]], canvas: .landscape1080) == nil)
    #expect(UnifyPlan.orientationMismatch(items: [portrait[0], landscape[0]], canvas: .landscape1080) == nil)
    #expect(UnifyPlan.orientationMismatch(items: portrait, canvas: .square1080) == nil)
    #expect(UnifyPlan.orientationMismatch(items: landscape, canvas: .landscape1080) == nil)
    #expect(UnifyPlan.orientationMismatch(items: portrait, canvas: .portrait1080) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPlanItemIssuesRoundTripAndDecodeLegacyJSON() throws {
    let issues = [
        UnifyPlan.ItemIssue(file: "/media/offline.mov", readError: "Can't read this file. It may have moved or be offline."),
    ]
    let planWithIssues = try Unify.plan(items: photos(2), options: UnifyOptions(), itemIssues: issues)
    #expect(planWithIssues.itemIssues == issues)
    let encodedWithIssues = try JSONEncoder().encode(planWithIssues)
    let decodedWithIssues = try JSONDecoder().decode(UnifyPlan.self, from: encodedWithIssues)
    #expect(decodedWithIssues == planWithIssues)
    #expect(decodedWithIssues.itemIssues == issues)

    // Empty itemIssues is omitted on encode and decodes cleanly from legacy JSON without the key.
    let cleanPlan = try Unify.plan(items: photos(2), options: UnifyOptions())
    #expect(cleanPlan.itemIssues.isEmpty)
    let cleanData = try JSONEncoder().encode(cleanPlan)
    let cleanObject = try #require(try JSONSerialization.jsonObject(with: cleanData) as? [String: Any])
    #expect(cleanObject["itemIssues"] == nil)
    let decodedClean = try JSONDecoder().decode(UnifyPlan.self, from: cleanData)
    #expect(decodedClean == cleanPlan && decodedClean.itemIssues.isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyBeforeAfterShortShotsHoldOriginalForHalfSecond() throws {
    let items = [photo("a"), clip("short", duration: 1.5), photo("b")]
    for transition in UnifyTransition.allCases {
        var options = UnifyOptions(style: .beforeAfter)
        options.transition = transition
        options.photoSeconds = 1.5
        options.maxClipSeconds = 1.5
        let plan = try Unify.plan(items: items, options: options)
        let segment = try #require(plan.segments.first { $0.kind == .clip })
        let comparison = try #require(segment.comparison)
        let span = plan.clearSpan(of: segment.index)
        #expect(comparison.beforeEnd - span.lowerBound >= UnifyPlan.Comparison.shortBeforeHold - 1e-9, "\(transition)")
        #expect(comparison.wipeEnd > comparison.beforeEnd && comparison.wipeEnd <= span.upperBound + 1e-9, "\(transition)")
    }

    // Shots shorter than 0.8 s clamp cleanly without overlapping transitions or collapsing the wipe.
    let subThreshold = UnifyPlan.Comparison.fitted(duration: 0.6, clearIn: 0, clearOut: 0.6)
    #expect(subThreshold.beforeEnd > 0 && subThreshold.wipeEnd > subThreshold.beforeEnd && subThreshold.wipeEnd < 0.6)
}
