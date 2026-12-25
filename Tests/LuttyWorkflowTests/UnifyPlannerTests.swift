import CoreGraphics
import Foundation
import LuttyFoundation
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

    // A transition never takes more than 40 % of a short shot.
    options.transition = .dissolve
    options.photoSeconds = 1
    options.transitionSeconds = 2
    let short = try Unify.plan(items: photos(3), options: options)
    #expect(near(short.segments[1].transitionSeconds, 0.4))
    #expect(near(short.segments[1].start, 0.6))
    #expect(short.segments[0].fadeIn <= 0.4 + 1e-9)

    // A reel of picks keeps its own pace while it is short, also in a style that aims for 30 seconds, and is held to
    // 30 when there are many.
    for style in [UnifyStyle.slideshow, .highlights] {
        let reel = UnifyOptions.shortReel(style, canvas: .portrait1080)
        let few = try Unify.plan(items: photos(3), options: reel.keptShort(for: photos(3)))
        #expect(few.segments.allSatisfy { near($0.duration, style.recipe.photoSeconds, 0.05) }, "\(style)")
        let many = try Unify.plan(items: photos(30), options: reel.keptShort(for: photos(30)))
        #expect(near(many.duration, 30, 0.6) && many.segments.count == 30, "\(style)")
    }

    // Edit for Me: exact planner frame accounting with transitions and title/end cards, too little material,
    // kept shots exceeding target, and Beat Sync preservation.
    var editOptions = UnifyOptions(style: .slideshow)
    editOptions.title = UnifyCard(title: "Opening", seconds: 2)
    editOptions.endCard = UnifyCard(title: "Fin", seconds: 2)
    editOptions.targetSeconds = 20
    let fitted = try Unify.editForMe(UnifyEditForMeInput(
        candidates: photos(6).map { UnifyEditCandidate(item: $0) },
        options: editOptions
    ))
    let frame = 1.0 / Double(editOptions.fps)
    #expect(abs(fitted.plan.duration - 20.0) <= frame + 1e-9)
    #expect(fitted.plan.frameCount == Int((fitted.plan.duration * Double(editOptions.fps)).rounded()))
    let replanned = try Unify.plan(items: fitted.items, options: fitted.commit.options)
    #expect(replanned.duration == fitted.plan.duration && replanned.frameCount == fitted.plan.frameCount)
    #expect(fitted.notice == nil)

    // Too little material gives a shorter reel and a plain notice, never repeating files.
    let twoClips = [clip("short1", duration: 3), clip("short2", duration: 3)]
    var scarceOptions = UnifyOptions(style: .slideshow)
    scarceOptions.targetSeconds = 30
    let scarce = try Unify.editForMe(UnifyEditForMeInput(
        candidates: twoClips.map { UnifyEditCandidate(item: $0) },
        options: scarceOptions
    ))
    #expect(scarce.items.count == 2 && Set(scarce.items.map(\.url)).count == 2)
    #expect(scarce.plan.duration < 10.0)
    #expect(scarce.notice != nil)

    // When kept shots alone exceed the target length, keep them all unchanged and say so.
    var overTargetOptions = UnifyOptions(style: .slideshow)
    overTargetOptions.transition = .cut
    overTargetOptions.targetSeconds = 12
    let pA = photo("keptA")
    let pB = photo("keptB")
    let pExtra = photo("extra")
    let overKept = try Unify.editForMe(UnifyEditForMeInput(
        candidates: [pA, pB, pExtra].map { UnifyEditCandidate(item: $0) },
        options: overTargetOptions,
        kept: [
            UnifyKeptShot(url: pA.url, duration: 10, reason: "Kept A"),
            UnifyKeptShot(url: pB.url, duration: 10, reason: "Kept B"),
        ]
    ))
    #expect(overKept.items.map(\.url) == [pA.url, pB.url])
    #expect(near(overKept.plan.duration, 20.0, frame))
    #expect(overKept.notice != nil)

    // Beat Sync, chosen style and soundtrack stay intact across Edit for Me.
    var beatOptions = UnifyOptions(style: .cinematic)
    beatOptions.beatSync = true
    beatOptions.audio.soundtrack = URL(fileURLWithPath: "/media/track.wav")
    beatOptions.targetSeconds = 12
    let track = UnifySoundtrack(duration: 4.0, tempo: 120, beats: [0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5])
    let beatResult = try Unify.editForMe(UnifyEditForMeInput(
        candidates: photos(5).map { UnifyEditCandidate(item: $0) },
        options: beatOptions,
        soundtrack: track
    ))
    #expect(beatResult.plan.beatSynced)
    #expect(beatResult.commit.options.style == .cinematic)
    #expect(beatResult.commit.options.audio.soundtrack == beatOptions.audio.soundtrack)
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

    // Edit for Me: rejects, blur, shake and near duplicates stay out; kept shots survive a second run unchanged;
    // unanalysed files still take part; identical input gives identical output.
    func cullScore(sharpness: Float, composite: Float, blurry: Bool = false, faces: [CullFace] = [],
                   vector: [Float]? = nil, date: Date? = nil) -> CullAnalysis {
        CullAnalysis(
            sharpnessScore: sharpness,
            isBlurry: blurry,
            clippedHighlights: 0,
            crushedShadows: 0,
            meanLuminance: 0.5,
            isOverexposed: false,
            isUnderexposed: false,
            faces: faces,
            compositeScore: composite,
            featurePrintData: vector.map(CullGrouper.encodeFeaturePrint(floats:)),
            captureDate: date
        )
    }

    let wideOpener = UnifyItem(url: URL(fileURLWithPath: "/media/wide-open.jpg"), kind: .photo, width: 4000, height: 2250,
                               captureDate: Date(timeIntervalSince1970: 1 * day))
    let rejectedItem = photo("rejected", date: Date(timeIntervalSince1970: 1.5 * day))
    let blurryItem = photo("blurry", date: Date(timeIntervalSince1970: 2 * day))
    let shakyClip = clip("shaky", duration: 6)
    let dupBest = photo("dup-best", date: Date(timeIntervalSince1970: 3 * day))
    let dupCopy = photo("dup-copy", date: Date(timeIntervalSince1970: 3 * day + 2))
    let burstBest = photo("burst-best", date: Date(timeIntervalSince1970: 4 * day))
    let burstCopy = photo("burst-copy", date: Date(timeIntervalSince1970: 4 * day + 1))
    let unanalysed = photo("unanalysed", date: Date(timeIntervalSince1970: 5 * day))
    let faceEnd = photo("face-end", date: Date(timeIntervalSince1970: 6 * day))
    let goodFace = CullFace(boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.25, height: 0.3), captureQuality: 0.9, eyesClosed: false)

    let editCandidates: [UnifyEditCandidate] = [
        UnifyEditCandidate(item: wideOpener, mark: .pick, stars: 5,
                           cull: cullScore(sharpness: 0.85, composite: 0.85, vector: [1, 0, 0, 0], date: wideOpener.captureDate)),
        UnifyEditCandidate(item: rejectedItem, mark: .reject, stars: 5,
                           cull: cullScore(sharpness: 0.95, composite: 0.95, vector: [0, 1, 0, 0], date: rejectedItem.captureDate)),
        UnifyEditCandidate(item: blurryItem, stars: 4,
                           cull: cullScore(sharpness: 0.1, composite: 0.2, blurry: true, vector: [0, 0, 1, 0], date: blurryItem.captureDate)),
        UnifyEditCandidate(item: shakyClip, shakeScore: 0.9),
        UnifyEditCandidate(item: dupBest, mark: .pick, stars: 5,
                           cull: cullScore(sharpness: 0.88, composite: 0.86, vector: [0, 0, 0, 1], date: dupBest.captureDate)),
        UnifyEditCandidate(item: dupCopy, stars: 2,
                           cull: cullScore(sharpness: 0.65, composite: 0.60, vector: [0, 0, 0, 1], date: dupCopy.captureDate)),
        UnifyEditCandidate(item: burstBest, stars: 4, duplicateGroup: "burst-1",
                           cull: cullScore(sharpness: 0.80, composite: 0.78, date: burstBest.captureDate)),
        UnifyEditCandidate(item: burstCopy, stars: 1, duplicateGroup: "burst-1",
                           cull: cullScore(sharpness: 0.55, composite: 0.50, date: burstCopy.captureDate)),
        UnifyEditCandidate(item: unanalysed),
        UnifyEditCandidate(item: faceEnd, mark: .pick, stars: 5,
                           cull: cullScore(sharpness: 0.90, composite: 0.90, faces: [goodFace], vector: [0.5, 0.5, 0.5, 0.5], date: faceEnd.captureDate)),
    ]

    var editOpts = UnifyOptions(style: .slideshow)
    editOpts.targetSeconds = 20
    let editInput = UnifyEditForMeInput(candidates: editCandidates, options: editOpts)
    let cutA = try Unify.editForMe(editInput)
    let cutB = try Unify.editForMe(editInput)
    #expect(cutA == cutB, "Edit for Me must be completely deterministic")

    let chosenURLs = cutA.items.map(\.url)
    #expect(!chosenURLs.contains(rejectedItem.url))
    #expect(!chosenURLs.contains(blurryItem.url))
    #expect(!chosenURLs.contains(shakyClip.url))
    #expect(chosenURLs.contains(dupBest.url) && !chosenURLs.contains(dupCopy.url))
    #expect(chosenURLs.contains(burstBest.url) && !chosenURLs.contains(burstCopy.url))
    #expect(chosenURLs.contains(unanalysed.url))
    #expect(chosenURLs.first == wideOpener.url)
    #expect(cutA.plan.segments.allSatisfy { !($0.reason ?? "").isEmpty })

    // Kept shots survive a second Edit for Me run with their exact file, range, duration and relative order.
    let keptClip = clip("kept-clip", duration: 12)
    let secondPool = editCandidates + [UnifyEditCandidate(item: keptClip)]
    var secondOpts = UnifyOptions(style: .slideshow)
    secondOpts.targetSeconds = 18
    let keptPins = [
        UnifyKeptShot(url: unanalysed.url, duration: 2.5, reason: "Kept photo"),
        UnifyKeptShot(url: keptClip.url, sourceStart: 3.0, duration: 3.5, reason: "Kept clip"),
    ]
    let secondCut = try Unify.editForMe(UnifyEditForMeInput(
        candidates: secondPool,
        options: secondOpts,
        kept: keptPins
    ))
    let firstKeptIndex = try #require(secondCut.plan.segments.firstIndex { $0.source == unanalysed.url.path })
    let secondKeptIndex = try #require(secondCut.plan.segments.firstIndex { $0.source == keptClip.url.path })
    #expect(firstKeptIndex < secondKeptIndex)
    #expect(secondCut.plan.segments[firstKeptIndex].kept)
    #expect(near(secondCut.plan.segments[firstKeptIndex].duration, 2.5, 1e-4))
    #expect(secondCut.plan.segments[secondKeptIndex].kept)
    #expect(near(secondCut.plan.segments[secondKeptIndex].sourceStart ?? -1, 3.0, 1e-4))
    #expect(near(secondCut.plan.segments[secondKeptIndex].duration, 3.5, 1e-4))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyTrimsClipsToTheirSoundAndLoudestPartAndNeverToNothing() throws {
    var options = UnifyOptions()
    options.trim = .init(mode: .fixed, startSeconds: 2, endSeconds: 3)
    let long = try Unify.plan(items: [clip("long", duration: 10)], options: options).segments[0]
    #expect(near(long.sourceStart ?? -1, 2) && near(long.sourceDuration ?? -1, 5) && near(long.duration, 5))

    options.trim = .init(mode: .fixed, startSeconds: 2, endSeconds: 2)
    let short = try Unify.plan(items: [clip("short", duration: 2)], options: options).segments[0]
    #expect(near(short.sourceStart ?? -1, 0.5) && near(short.duration, 1))
    let tiny = try Unify.plan(items: [clip("tiny", duration: 0.8)], options: options).segments[0]
    #expect(near(tiny.sourceStart ?? -1, 0) && near(tiny.duration, 0.8))

    // Trimming to sound keeps a little room on both sides, and leaves a clip without sound alone.
    let envelope = activity(duration: 8, loud: 2...6)
    #expect(envelope.soundRange.map { near($0.lowerBound, 2) && near($0.upperBound, 6) } == true)
    options.trim = .init(mode: .audio)
    let talk = try Unify.plan(items: [clip("talk", duration: 8, audio: true, activity: envelope)], options: options).segments[0]
    #expect(near(talk.sourceStart ?? -1, 1.85) && near(talk.duration, 4.3))
    let silent = try Unify.plan(items: [clip("mute", duration: 8)], options: options).segments[0]
    #expect(near(silent.sourceStart ?? -1, 0) && near(silent.duration, 8))

    // A clip longer than the limit plays its loudest part, or its middle when nothing stands out.
    options = UnifyOptions()
    options.maxClipSeconds = 4
    let loud = try Unify.plan(items: [clip("loud", duration: 20, audio: true, activity: activity(duration: 20, loud: 12...16))],
                              options: options).segments[0]
    #expect(near(loud.sourceStart ?? -1, 12, 0.051) && near(loud.duration, 4))
    let quiet = try Unify.plan(items: [clip("quiet", duration: 20)], options: options).segments[0]
    #expect(near(quiet.sourceStart ?? -1, 8))
    options.fullClips = true
    #expect(near(try Unify.plan(items: [clip("full", duration: 20)], options: options).segments[0].duration, 20))

    // Edit for Me prefers saved Moments and steady parts with faces over shaky parts of a clip.
    var momentOpts = UnifyOptions(style: .slideshow)
    momentOpts.maxClipSeconds = 4
    momentOpts.targetSeconds = 3
    let momentClip = clip("moment", duration: 20)
    let momentResult = try Unify.editForMe(UnifyEditForMeInput(
        candidates: [UnifyEditCandidate(
            item: momentClip,
            moments: [.init(start: 10, end: 13, isSaved: true, score: 0.95, hasFaces: true)]
        )],
        options: momentOpts
    ))
    let momentSeg = try #require(momentResult.plan.segments.first)
    #expect(near(momentSeg.sourceStart ?? -1, 10, 0.1) && near(momentSeg.duration, 3, 0.1))
    #expect(momentSeg.reason?.contains("Saved moment") == true)

    let steadyClip = clip("steady-half", duration: 10)
    let shakeBins: [Float] = Array(repeating: 0.9, count: 10) + Array(repeating: 0.05, count: 10)
    let faceBins: [Float] = Array(repeating: 0.0, count: 10) + Array(repeating: 0.9, count: 10)
    let steadyResult = try Unify.editForMe(UnifyEditForMeInput(
        candidates: [UnifyEditCandidate(
            item: steadyClip,
            clipQuality: .init(binSeconds: 0.5, shake: shakeBins, faces: faceBins)
        )],
        options: momentOpts
    ))
    let steadySeg = try #require(steadyResult.plan.segments.first)
    #expect((steadySeg.sourceStart ?? 0) >= 4.5)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPicturesAddVibeDeltasOnTopOfBaseAdjustments() throws {
    // Every tone control scales with the vibe's strength and adds to the item's own, within its limits.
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
    var negative = PictureAdjustments()
    negative.definition = -0.5
    #expect(PictureAdjustments().adding(negative).definition == 0)

    // A vibe replaces the item's look and styles and adds its tones.
    var grade = Grade()
    grade.picture.exposure = 3.8
    grade.picture.vignette = 0.2
    grade.styleLayers = [StyleLayerDecision()]
    var options = UnifyOptions(style: .nightVibe)
    var segment = try Unify.plan(items: [photo("bright", luma: 0.8)], options: options).segments[0]
    let vignette = try #require(segment.look).picture.vignette
    segment.look?.picture.exposure = 1
    let result = grade.unify(segment)
    #expect(result.picture.exposure == 4)
    #expect(near(result.picture.vignette, 0.2 + vignette))
    #expect(result.look?.stockLook == .starkMono && result.styleLayers.isEmpty)
    #expect(grade.unifyBefore.look == nil && grade.unifyBefore.picture == PictureAdjustments())

    // Keeping edits uses each item's own grade instead.
    options.styling = .keepEdits
    let kept = try Unify.plan(items: [photo("a", edited: true), photo("b")], options: options)
    #expect(kept.segments.count == 2 && kept.segments.allSatisfy { $0.grading == .edits && $0.look == nil })
    #expect(kept.segments[0].lookTitle == "Your Edits")
    #expect(kept.warnings.isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyPrepareCollectingIssuesIsolatesPerFileReadErrors() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "LuttyUnifyIssues-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let goodURL = dir.appending(path: "good.png")
    let badURL = dir.appending(path: "corrupt.jpg")
    try ImageTestFixture.writeSolidPNG(to: goodURL)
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
