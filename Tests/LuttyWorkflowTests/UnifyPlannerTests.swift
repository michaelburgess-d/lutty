import CoreGraphics
import CoreMedia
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

private func cullScore(sharpness: Float, composite: Float, blurry: Bool = false, faces: [CullFace] = [],
                       vector: [Float]? = nil, date: Date? = nil) -> CullAnalysis {
    CullAnalysis(sharpnessScore: sharpness, isBlurry: blurry, clippedHighlights: 0, crushedShadows: 0,
                 meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false, faces: faces,
                 compositeScore: composite, featurePrintData: vector.map(CullGrouper.encodeFeaturePrint(floats:)),
                 captureDate: date)
}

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

    // Edit for Me fits its target to the frame, with cards and transitions, and the planner agrees with it.
    var editOptions = UnifyOptions(style: .slideshow)
    editOptions.title = UnifyCard(title: "Opening", seconds: 2)
    editOptions.endCard = UnifyCard(title: "Fin", seconds: 2)
    editOptions.targetSeconds = 20
    let six = photos(6).map { UnifyEditCandidate(item: $0) }
    let fitted = try Unify.editForMe(six, options: editOptions)
    let frame = 1.0 / Double(editOptions.fps)
    #expect(near(fitted.plan.duration, 20, frame + 1e-9))
    let replanned = try Unify.plan(items: fitted.items, options: fitted.commit.options)
    #expect(replanned.duration == fitted.plan.duration && replanned.frameCount == fitted.plan.frameCount)
    #expect(fitted.notice == nil)

    // With more material than fits, the weaker shots are left out rather than every shot being cut short.
    var roomy = UnifyOptions(style: .slideshow)
    roomy.transition = .cut
    roomy.targetSeconds = 20
    let rated = photos(12).enumerated().map { index, item in
        UnifyEditCandidate(item: item, cull: cullScore(sharpness: 0.5, composite: index < 8 ? 0.2 : 0.9))
    }
    let strongest = try Unify.editForMe(rated, options: roomy)
    #expect(Set(strongest.items.map(\.url)) == Set(photos(12).suffix(4).map(\.url)))
    #expect(strongest.plan.segments.allSatisfy { near($0.duration, 5, 1e-4) })

    // Too little material gives a shorter reel and says so. No file plays twice, and no clip runs past its end.
    let twoClips = [clip("short1", duration: 3), clip("short2", duration: 3)]
    var scarceOptions = UnifyOptions(style: .slideshow)
    scarceOptions.targetSeconds = 30
    let scarce = try Unify.editForMe(twoClips.map { UnifyEditCandidate(item: $0) }, options: scarceOptions)
    #expect(scarce.items.count == 2 && near(scarce.plan.duration, 5.2, frame))
    #expect(scarce.notice?.contains("enough material") == true)

    // Kept shots longer than the target all stay, unchanged, and nothing is added. Long cards are not blamed on them.
    var overTarget = roomy
    overTarget.targetSeconds = 12
    let keptPair = [photo("keptA"), photo("keptB")]
    for item in keptPair { overTarget.setShotSettings(UnifyShotSettings(kept: true, duration: 10), for: item.url) }
    let overKept = try Unify.editForMe((keptPair + [photo("extra")]).map { UnifyEditCandidate(item: $0) },
                                       options: overTarget)
    #expect(overKept.items.map(\.url) == keptPair.map(\.url))
    #expect(near(overKept.plan.duration, 20, frame))
    #expect(overKept.notice?.contains("kept shots") == true)
    editOptions.targetSeconds = 2
    let longCards = try Unify.editForMe(six, options: editOptions)
    #expect(longCards.items.count == 1)
    #expect(longCards.notice?.hasPrefix("These shots") == true)

    // Beat Sync cuts the other shots to the beat, and never the length or transitions of a kept one.
    let track = UnifySoundtrack(duration: 4.0, tempo: 120, beats: [0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5])
    var keptBeat = UnifyOptions(style: .slideshow)
    keptBeat.beatSync = true
    keptBeat.photoSeconds = 3
    keptBeat.setShotSettings(UnifyShotSettings(kept: true, duration: 1.5), for: photos(3)[1].url)
    let oneKept = try Unify.plan(items: photos(3), options: keptBeat, soundtrack: track)
    #expect(oneKept.beatSynced && near(oneKept.segments[1].duration, 1.5, 1e-9))
    #expect(near(oneKept.segments[1].transitionSeconds, 0.6) && near(oneKept.segments[2].transitionSeconds, 0.6))

    // Two kept shots stay in the reel's order, here against their dates, with everything overlapping as it should.
    let dated = (0..<6).map { photo("q\($0)", date: Date(timeIntervalSince1970: Double($0) * 86_400)) }
    var beatOptions = UnifyOptions(style: .memories)
    beatOptions.beatSync = true
    beatOptions.audio.soundtrack = URL(fileURLWithPath: "/media/track.wav")
    beatOptions.targetSeconds = 20
    beatOptions.setShotSettings(UnifyShotSettings(kept: true, duration: 2.3), for: dated[4].url)
    beatOptions.setShotSettings(UnifyShotSettings(kept: true, duration: 3.1), for: dated[1].url)
    let reelOrder = [4, 1, 0, 2, 3, 5].map { UnifyEditCandidate(item: dated[$0]) }
    let beatCut = try Unify.editForMe(reelOrder, options: beatOptions, soundtrack: track)
    let beatSegments = beatCut.plan.segments
    let keptSegments = beatSegments.filter(\.kept)
    #expect(keptSegments.map(\.source) == [dated[4].url.path, dated[1].url.path])
    #expect(keptSegments.count == 2 && zip(keptSegments, [2.3, 3.1]).allSatisfy { near($0.duration, $1, 1e-9) })
    let onBeat = beatSegments.filter { !$0.kept }
    #expect(beatCut.plan.beatSynced && onBeat.count >= 3)
    #expect(onBeat.allSatisfy { ($0.beats ?? 0) > 0 })
    for (previous, next) in zip(beatSegments, beatSegments.dropFirst()) {
        #expect(next.transitionSeconds > 0)
        #expect(near(next.start, previous.start + previous.duration - next.transitionSeconds))
    }
    #expect(beatCut.commit.options.style == .memories && beatCut.commit.options.audio == beatOptions.audio)

    // A kept shot without an explicit duration stays at its natural length instead of being rescaled,
    // and Edit for Me resolves its duration and start into the saved shot settings.
    var keptNoDuration = UnifyOptions(style: .slideshow)
    keptNoDuration.transition = .cut
    keptNoDuration.maxClipSeconds = 6
    keptNoDuration.targetSeconds = 12
    let freeClip = clip("kept-auto", duration: 20)
    keptNoDuration.setShotSettings(UnifyShotSettings(kept: true), for: freeClip.url)
    let keptAutoPlan = try Unify.plan(items: [freeClip] + photos(4), options: keptNoDuration)
    #expect(near(keptAutoPlan.segments[0].duration, 6, 1e-6))
    let keptAutoCut = try Unify.editForMe(([freeClip] + photos(4)).map { UnifyEditCandidate(item: $0) },
                                          options: keptNoDuration)
    let savedKept = try #require(keptAutoCut.commit.options.shotSettings(for: freeClip.url))
    #expect(savedKept.kept && near(savedKept.duration ?? -1, 6, 1e-6))
    #expect(savedKept.sourceStart != nil)
    #expect(near(keptAutoCut.plan.segments.first(where: { $0.source == freeClip.url.path })?.duration ?? -1, 6, 1e-6))

    // Explicit short durations are respected without an artificial 0.1 s floor.
    var subTenth = UnifyOptions(style: .slideshow)
    subTenth.transition = .cut
    subTenth.setShotSettings(UnifyShotSettings(kept: true, duration: 0.05), for: photos(1)[0].url)
    let subTenthPlan = try Unify.plan(items: photos(1), options: subTenth)
    #expect(near(subTenthPlan.segments[0].duration, 0.05, 1e-6))

    // Whole Moments: a Moment longer than maxClipSeconds is used whole, the weakest shot is dropped rather than
    // cutting into a Moment, and only a Moment longer than the whole target may be shortened.
    var wholeOpts = UnifyOptions(style: .highlights)
    wholeOpts.transition = .cut
    wholeOpts.maxClipSeconds = 4
    wholeOpts.targetSeconds = 15
    var longMomentA = UnifyEditCandidate(item: clip("moment-a", duration: 20), stars: 5)
    longMomentA.suggestedMoments = [3...10] // 7 s > maxClipSeconds (4 s)
    longMomentA.suggestedMomentScores = [0.9]
    var longMomentB = UnifyEditCandidate(item: clip("moment-b", duration: 20), stars: 4)
    longMomentB.suggestedMoments = [5...12] // 7 s > maxClipSeconds (4 s)
    longMomentB.suggestedMomentScores = [0.8]
    var weakMomentC = UnifyEditCandidate(item: clip("moment-c", duration: 20), stars: 1)
    weakMomentC.suggestedMoments = [2...8] // 6 s; 7 + 7 + 6 = 20 > 15 -> must drop weakMomentC instead of cutting
    weakMomentC.suggestedMomentScores = [0.3]
    let wholeCut = try Unify.editForMe([longMomentA, longMomentB, weakMomentC], options: wholeOpts)
    #expect(Set(wholeCut.items.map(\.url)) == Set([longMomentA.item.url, longMomentB.item.url]))
    #expect(wholeCut.plan.segments.allSatisfy { near($0.duration, 7, 1e-6) })
    let segA = try #require(wholeCut.plan.segments.first(where: { $0.source == longMomentA.item.url.path }))
    #expect(near(segA.sourceStart ?? -1, 3, 1e-6) && near(segA.duration, 7, 1e-6))

    var hugeTarget = wholeOpts
    hugeTarget.targetSeconds = 10
    var giantMoment = UnifyEditCandidate(item: clip("giant", duration: 25))
    giantMoment.suggestedMoments = [2...18] // 16 s > target (10 s) -> allowed to shorten to target
    giantMoment.suggestedMomentScores = [0.9]
    let shortenedGiant = try Unify.editForMe([giantMoment], options: hugeTarget)
    #expect(near(shortenedGiant.plan.segments[0].duration, 10, 1e-6))
    #expect((shortenedGiant.plan.segments[0].sourceStart ?? -1) >= 2 - 1e-6)

    // Highlights without Edit for Me uses a clip's best known Moment whole, without capping to maxClipSeconds.
    let knownClip = UnifyItem(
        url: URL(fileURLWithPath: "/media/known-moment.mov"),
        kind: .clip,
        width: 1920,
        height: 1080,
        duration: 20,
        fps: 30,
        knownMoments: [UnifyKnownMoment(start: 4, end: 11, isSaved: false, score: 0.85)]
    )
    let highlightsPlan = try Unify.plan(items: [knownClip], options: UnifyOptions(style: .highlights))
    #expect(near(highlightsPlan.segments[0].sourceStart ?? -1, 4, 1e-6))
    #expect(near(highlightsPlan.segments[0].duration, 7, 1e-6))

    // Swap Shot: replaces only the chosen shot, preserves other shots' order and length, marks the swapped shot kept,
    // and cycling goes through every alternative (another Moment on the same clip and unused pool files) and comes round.
    var multiMoment = UnifyEditCandidate(item: clip("multi-m", duration: 30), stars: 5)
    multiMoment.suggestedMoments = [2...7, 15...21]
    multiMoment.suggestedMomentScores = [0.9, 0.7]
    let swapPhotoA = UnifyEditCandidate(item: photo("swap-a"), stars: 5)
    let swapPhotoB = UnifyEditCandidate(item: photo("swap-b"), stars: 2)
    var swapOpts = UnifyOptions(style: .slideshow)
    swapOpts.transition = .cut
    swapOpts.targetSeconds = 10
    let swapStart = try Unify.editForMe([swapPhotoA, multiMoment, swapPhotoB], options: swapOpts)
    let clipIdx = try #require(swapStart.items.firstIndex(where: { $0.url == multiMoment.item.url }))
    let photoIdx = 1 - clipIdx
    let alts = swapStart.alternatives[clipIdx]
    #expect(alts.count == 2)
    #expect(alts.contains(where: { $0.file == multiMoment.item.url.path && near($0.start ?? -1, 15, 1e-6) && near($0.duration, 6, 1e-6) }))
    #expect(alts.contains(where: { $0.file == swapPhotoB.item.url.path }))
    let originalChoice = UnifyShotAlternative(
        file: multiMoment.item.url.path,
        start: swapStart.plan.segments[clipIdx].sourceStart,
        duration: swapStart.plan.segments[clipIdx].duration,
        reason: swapStart.plan.segments[clipIdx].reason
    )
    let ring = [originalChoice] + alts
    let otherURLBefore = swapStart.items[photoIdx].url
    let otherDurBefore = swapStart.plan.segments[photoIdx].duration
    let swap1 = Unify.applySwap(at: clipIdx, to: ring[1], in: swapStart.commit.files,
                                options: swapStart.commit.options, plan: swapStart.plan)
    let swap1Items = swap1.files.map { url in
        [swapPhotoA.item, multiMoment.item, swapPhotoB.item].first(where: { $0.url == url })!
    }
    let swap1Plan = try Unify.plan(items: swap1Items, options: swap1.options)
    #expect(swap1.files[photoIdx] == otherURLBefore && near(swap1Plan.segments[photoIdx].duration, otherDurBefore, 1e-6))
    #expect(swap1Plan.segments[clipIdx].kept == true)
    #expect(swap1Plan.segments[clipIdx].source == ring[1].file && near(swap1Plan.segments[clipIdx].duration, ring[1].duration, 1e-6))
    let swap2 = Unify.applySwap(at: clipIdx, to: ring[2], in: swap1.files, options: swap1.options, plan: swap1Plan)
    let swap2Items = swap2.files.map { url in
        [swapPhotoA.item, multiMoment.item, swapPhotoB.item].first(where: { $0.url == url })!
    }
    let swap2Plan = try Unify.plan(items: swap2Items, options: swap2.options)
    #expect(swap2Plan.segments[clipIdx].source == ring[2].file)
    let swapWrap = Unify.applySwap(at: clipIdx, to: ring[0], in: swap2.files, options: swap2.options, plan: swap2Plan)
    #expect(swapWrap.files[clipIdx].path == originalChoice.file)
    #expect(near(swapWrap.options.shotSettings(for: swapWrap.files[clipIdx])?.sourceStart ?? -1, originalChoice.start ?? -2, 1e-6))

    // Multiple shots from one recording: Edit for Me prefers distinct recordings when enough exist, takes multiple
    // non-overlapping Moments from one recording when needed, and plays same-recording shots in filmed order.
    var richClip = UnifyEditCandidate(item: clip("rich", duration: 30), stars: 5)
    richClip.suggestedMoments = [18...23, 2...7, 10...14] // intentionally out of chronological order
    richClip.suggestedMomentScores = [0.95, 0.85, 0.80]
    var secondClip = UnifyEditCandidate(item: clip("second", duration: 20), stars: 4)
    secondClip.suggestedMoments = [4...9]
    secondClip.suggestedMomentScores = [0.75]
    var preferDistinctOpts = UnifyOptions(style: .slideshow)
    preferDistinctOpts.transition = .cut
    preferDistinctOpts.targetSeconds = 10
    let distinctCut = try Unify.editForMe([richClip, secondClip], options: preferDistinctOpts)
    #expect(Set(distinctCut.items.map(\.url)) == Set([richClip.item.url, secondClip.item.url]))
    #expect(distinctCut.items.count == 2 && distinctCut.commit.options.shotIDs == nil)

    var multiShotOpts = UnifyOptions(style: .slideshow)
    multiShotOpts.transition = .cut
    multiShotOpts.targetSeconds = 15
    let multiShotCut = try Unify.editForMe([richClip], options: multiShotOpts)
    #expect(multiShotCut.items.count == 3)
    #expect(multiShotCut.commit.options.shotIDs?.count == 3)
    let filmedStarts = multiShotCut.plan.segments.compactMap(\.sourceStart)
    #expect(filmedStarts.count == 3 && near(filmedStarts[0], 2, 1e-6) && near(filmedStarts[1], 10, 1e-6) && near(filmedStarts[2], 18, 1e-6))

    // Duplicate Shot, moving a repeated file's shots, saving/reopening, and Undo all keep each shot's own range.
    let dupClip = UnifyItem(
        url: URL(fileURLWithPath: "/media/dup-source.mov"),
        kind: .clip,
        width: 1920,
        height: 1080,
        duration: 30,
        fps: 30,
        knownMoments: [
            UnifyKnownMoment(start: 2, end: 7, isSaved: false, score: 0.9),
            UnifyKnownMoment(start: 14, end: 19, isSaved: false, score: 0.8),
        ]
    )
    var dupBaseOpts = UnifyOptions(style: .slideshow)
    dupBaseOpts.transition = .cut
    dupBaseOpts.setShotSettings(UnifyShotSettings(sourceStart: 2, duration: 5), for: dupClip.url)
    let dupBaseCommit = UnifyCommit(files: [dupClip.url], options: dupBaseOpts)
    let dupBasePlan = try Unify.plan(items: [dupClip], options: dupBaseCommit.options)
    let duplicated = Unify.duplicateShot(at: 0, in: dupBaseCommit.files, items: [dupClip],
                                         options: dupBaseCommit.options, plan: dupBasePlan)
    #expect(duplicated.files == [dupClip.url, dupClip.url])
    let dupPlan = try Unify.plan(items: [dupClip, dupClip], options: duplicated.options)
    #expect(near(dupPlan.segments[0].sourceStart ?? -1, 2, 1e-6) && near(dupPlan.segments[0].duration, 5, 1e-6))
    #expect(near(dupPlan.segments[1].sourceStart ?? -1, 14, 1e-6) && near(dupPlan.segments[1].duration, 5, 1e-6))

    // Duplicating a third time (no unused Moments left) takes the part right after the duplicated shot.
    let duplicatedAgain = Unify.duplicateShot(at: 1, in: duplicated.files, items: [dupClip, dupClip],
                                              options: duplicated.options, plan: dupPlan)
    let dupAgainPlan = try Unify.plan(items: [dupClip, dupClip, dupClip], options: duplicatedAgain.options)
    #expect(near(dupAgainPlan.segments[2].sourceStart ?? -1, 19, 1e-6) && near(dupAgainPlan.segments[2].duration, 5, 1e-6))

    // Move shot 1 (14...19) before shot 0 (2...7): each shot keeps its own range across move, save/reopen and Undo.
    var movedOpts = duplicated.options
    let origIDs = try #require(movedOpts.shotIDs)
    movedOpts.shotIDs = [origIDs[1], origIDs[0]]
    let movedCommit = UnifyCommit(files: [dupClip.url, dupClip.url], options: movedOpts)
    let movedPlan = try Unify.plan(items: [dupClip, dupClip], options: movedCommit.options)
    #expect(near(movedPlan.segments[0].sourceStart ?? -1, 14, 1e-6) && near(movedPlan.segments[1].sourceStart ?? -1, 2, 1e-6))

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let reopened = try JSONDecoder().decode(UnifyCommit.self, from: try encoder.encode(movedCommit))
    #expect(reopened == movedCommit)
    let reopenedPlan = try Unify.plan(items: [dupClip, dupClip], options: reopened.options)
    #expect(near(reopenedPlan.segments[0].sourceStart ?? -1, 14, 1e-6) && near(reopenedPlan.segments[1].sourceStart ?? -1, 2, 1e-6))

    var history = UnifyHistory()
    let reorderLabel = history.record(from: duplicated, to: movedCommit, at: 1.0)
    #expect(reorderLabel == "Reorder Unify Media")
    let reorderBackLabel = history.record(from: movedCommit, to: duplicated, at: 1.1)
    #expect(reorderBackLabel == "Reorder Unify Media")
    #expect(history.undoLabels == ["Reorder Unify Media", "Reorder Unify Media"])
    let undoneBackStep = history.undo(from: duplicated)
    let undoneBack = try #require(undoneBackStep).state
    #expect(undoneBack == movedCommit)
    let undoneStep = history.undo(from: movedCommit)
    let undone = try #require(undoneStep).state
    let undonePlan = try Unify.plan(items: [dupClip, dupClip], options: undone.options)
    #expect(near(undonePlan.segments[0].sourceStart ?? -1, 2, 1e-6) && near(undonePlan.segments[1].sourceStart ?? -1, 14, 1e-6))

    // Removing shot 0 of [A, A] when shot 1 has no settings must not pass shot 0's settings onto shot 1.
    var removeFirstOpts = UnifyOptions(style: .slideshow)
    removeFirstOpts.shotIDs = [dupClip.url.path, "shot:2"]
    removeFirstOpts.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 2, duration: 5), forID: dupClip.url.path)
    let pairCommit = UnifyCommit(files: [dupClip.url, dupClip.url], options: removeFirstOpts)
    let afterRemoveFirst = pairCommit.removingShot(at: 0)
    #expect(afterRemoveFirst.files == [dupClip.url])
    #expect(afterRemoveFirst.options.shotIDs == nil)
    #expect(afterRemoveFirst.options.shots.isEmpty)

    // Beat Sync must not cut into a whole Moment (Edit for Me or Highlights) or resize other shots after Swap Shot,
    // and must not mark those shots as kept by the person.
    var beatMomentOpts = UnifyOptions(style: .highlights)
    beatMomentOpts.transition = .cut
    beatMomentOpts.beatSync = true
    beatMomentOpts.targetSeconds = 15
    var wholeBeatClip = UnifyEditCandidate(item: clip("beat-moment", duration: 20), stars: 5)
    wholeBeatClip.suggestedMoments = [2...9.3] // 7.3 s, not on the 0.5 s beat grid
    wholeBeatClip.suggestedMomentScores = [0.9]
    let beatPhoto = UnifyEditCandidate(item: photo("beat-photo"), stars: 4)
    let beatMomentCut = try Unify.editForMe([beatPhoto, wholeBeatClip], options: beatMomentOpts, soundtrack: track)
    let momentSeg = try #require(beatMomentCut.plan.segments.first(where: { $0.source == wholeBeatClip.item.url.path }))
    #expect(beatMomentCut.plan.beatSynced && !momentSeg.kept)
    #expect(near(momentSeg.sourceStart ?? -1, 2, 1e-6) && near(momentSeg.duration, 7.3, 1e-6))

    let knownBeatClip = UnifyItem(
        url: URL(fileURLWithPath: "/media/known-beat-moment.mov"),
        kind: .clip, width: 1920, height: 1080, duration: 20, fps: 30,
        knownMoments: [UnifyKnownMoment(start: 3, end: 10.3, isSaved: false, score: 0.9)]
    )
    var highlightsBeatOpts = UnifyOptions(style: .highlights)
    highlightsBeatOpts.transition = .cut
    highlightsBeatOpts.beatSync = true
    let highlightsBeatPlan = try Unify.plan(items: [knownBeatClip], options: highlightsBeatOpts, soundtrack: track)
    #expect(highlightsBeatPlan.beatSynced && !highlightsBeatPlan.segments[0].kept)
    #expect(near(highlightsBeatPlan.segments[0].sourceStart ?? -1, 3, 1e-6))
    #expect(near(highlightsBeatPlan.segments[0].duration, 7.3, 1e-6))

    // On a slow beat, a clip that is too short to reach the next one ends early instead of freezing on its last frame,
    // and one with more footage starts earlier. With dissolves, longer neighbours must not ask a clip for more either.
    let slowTrack = UnifySoundtrack(duration: 9, tempo: 40, beats: [0, 1.5, 3, 4.5, 6, 7.5])
    for transition in [UnifyTransition.cut, .dissolve] {
        for lengths in [[1.3, 1.3, 1.3], [1.3, 9, 1.3, 9], [9, 1.6, 9], [2.0, 1.0, 1.7, 3.1, 0.9]] {
            var slowOpts = UnifyOptions(style: .slideshow)
            slowOpts.transition = transition
            slowOpts.beatSync = true
            slowOpts.maxClipSeconds = 1.3
            let clips = lengths.enumerated().map { clip("slow-\($0.offset)", duration: $0.element) }
            let slowPlan = try Unify.plan(items: clips, options: slowOpts, soundtrack: slowTrack)
            #expect(slowPlan.beatSynced)
            for (segment, length) in zip(slowPlan.segments, lengths) {
                #expect(near(segment.sourceDuration ?? 0, segment.duration), "\(transition) \(lengths) \(segment.index)")
                #expect((segment.sourceStart ?? -1) >= -1e-9)
                #expect((segment.sourceStart ?? 0) + segment.duration <= length + 1e-6)
            }
        }
    }

    // Two shots of one recording change places: the playhead stays with the shot that was showing.
    let recording = clip("two-shots", duration: 20)
    var placeOpts = UnifyOptions(style: .slideshow)
    placeOpts.transition = .cut
    placeOpts.shotIDs = ["early", "late"]
    placeOpts.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 1, duration: 2), forID: "early")
    placeOpts.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 10, duration: 3), forID: "late")
    let beforeMove = try Unify.plan(items: [recording, recording], options: placeOpts)
    placeOpts.shotIDs = ["late", "early"]
    let afterMove = try Unify.plan(items: [recording, recording], options: placeOpts)
    #expect(near(afterMove.time(following: 0.5, in: beforeMove), 3.5))
    #expect(near(afterMove.time(following: 3, in: beforeMove), 1))

    var swapBeatOpts = UnifyOptions(style: .slideshow)
    swapBeatOpts.transition = .cut
    swapBeatOpts.beatSync = true
    swapBeatOpts.photoSeconds = 2.0
    let beatPair = [photo("sb-a"), photo("sb-b")]
    let beatPairPlan = try Unify.plan(items: beatPair, options: swapBeatOpts, soundtrack: track)
    let otherBeforeSwap = beatPairPlan.segments[1].duration
    let offBeatSwap = UnifyShotAlternative(file: photo("sb-c").url.path, duration: 2.3)
    let swappedBeatCommit = Unify.applySwap(at: 0, to: offBeatSwap, in: beatPair.map(\.url),
                                            options: swapBeatOpts, plan: beatPairPlan)
    let swappedBeatPlan = try Unify.plan(items: [photo("sb-c"), beatPair[1]], options: swappedBeatCommit.options,
                                         soundtrack: track)
    #expect(swappedBeatPlan.segments[0].kept && near(swappedBeatPlan.segments[0].duration, 2.3, 1e-6))
    #expect(!swappedBeatPlan.segments[1].kept && near(swappedBeatPlan.segments[1].duration, otherBeforeSwap, 1e-6))

    // Any real overlap (0...10 vs 8...16) is refused by Swap Shot, Duplicate Shot, and Edit for Me.
    let overlapItem = UnifyItem(
        url: URL(fileURLWithPath: "/media/overlap.mov"),
        kind: .clip, width: 1920, height: 1080, duration: 25, fps: 30,
        knownMoments: [
            UnifyKnownMoment(start: 0, end: 10, isSaved: false, score: 0.9),
            UnifyKnownMoment(start: 8, end: 16, isSaved: false, score: 0.8),
        ]
    )
    var overlapCand = UnifyEditCandidate(item: overlapItem, stars: 5)
    overlapCand.suggestedMoments = [0...10, 8...16]
    overlapCand.suggestedMomentScores = [0.9, 0.8]
    var overlapOpts = UnifyOptions(style: .slideshow)
    overlapOpts.transition = .cut
    overlapOpts.targetSeconds = 20
    let overlapCut = try Unify.editForMe([overlapCand], options: overlapOpts)
    #expect(overlapCut.items.count == 1)
    #expect(overlapCut.alternatives[0].isEmpty)
    #expect(!Unify.hasUnusedKnownMoment(in: overlapItem, trim: overlapOpts.trim, avoiding: [0...10]))
    let overlapDup = Unify.duplicateShot(at: 0, in: overlapCut.commit.files, items: [overlapItem],
                                         options: overlapCut.commit.options, plan: overlapCut.plan)
    let overlapDupPlan = try Unify.plan(items: [overlapItem, overlapItem], options: overlapDup.options)
    #expect((overlapDupPlan.segments[1].sourceStart ?? -1) >= 10 - 1e-6)

    // Duplicate Shot does not cap Moments at 30 s when the style has no target length.
    let longMomentItem = UnifyItem(
        url: URL(fileURLWithPath: "/media/long-moments.mov"),
        kind: .clip, width: 1920, height: 1080, duration: 90, fps: 30,
        knownMoments: [
            UnifyKnownMoment(start: 0, end: 5, isSaved: false, score: 0.9),
            UnifyKnownMoment(start: 10, end: 45, isSaved: false, score: 0.8),
        ]
    )
    var noTargetOpts = UnifyOptions(style: .slideshow)
    noTargetOpts.transition = .cut
    noTargetOpts.setShotSettings(UnifyShotSettings(sourceStart: 0, duration: 5), for: longMomentItem.url)
    let longBasePlan = try Unify.plan(items: [longMomentItem], options: noTargetOpts)
    let longDup = Unify.duplicateShot(at: 0, in: [longMomentItem.url], items: [longMomentItem],
                                      options: noTargetOpts, plan: longBasePlan)
    let longDupPlan = try Unify.plan(items: [longMomentItem, longMomentItem], options: longDup.options)
    #expect(near(longDupPlan.segments[1].sourceStart ?? -1, 10, 1e-6) && near(longDupPlan.segments[1].duration, 35, 1e-6))

    // Short Highlights reel preserves a 10 s whole Moment when it fits, and drops weaker Moments before cutting one.
    let shortMomentClip = UnifyItem(
        url: URL(fileURLWithPath: "/media/short-hl.mov"),
        kind: .clip, width: 1920, height: 1080, duration: 20, fps: 30,
        knownMoments: [UnifyKnownMoment(start: 2, end: 12, isSaved: true, score: 1.0)]
    )
    let hlShort = UnifyOptions.shortReel(.highlights, canvas: .portrait1080)
    let hlSingle = try Unify.plan(items: [shortMomentClip], options: hlShort.keptShort(for: [shortMomentClip]))
    #expect(near(hlSingle.segments[0].sourceStart ?? -1, 2, 1e-6) && near(hlSingle.segments[0].duration, 10, 1e-6))

    let overMoments = [
        UnifyItem(url: URL(fileURLWithPath: "/media/hl1.mov"), kind: .clip, width: 1920, height: 1080, duration: 20, fps: 30,
                  knownMoments: [UnifyKnownMoment(start: 1, end: 13, isSaved: false, score: 0.9)]),
        UnifyItem(url: URL(fileURLWithPath: "/media/hl2.mov"), kind: .clip, width: 1920, height: 1080, duration: 20, fps: 30,
                  knownMoments: [UnifyKnownMoment(start: 2, end: 14, isSaved: false, score: 0.8)]),
        UnifyItem(url: URL(fileURLWithPath: "/media/hl3.mov"), kind: .clip, width: 1920, height: 1080, duration: 20, fps: 30,
                  knownMoments: [UnifyKnownMoment(start: 3, end: 15, isSaved: false, score: 0.4)]),
    ]
    let hlOverflow = try Unify.plan(items: overMoments, options: hlShort.keptShort(for: overMoments))
    #expect(hlOverflow.segments.count == 2 && hlOverflow.duration <= UnifyOptions.shortReelSeconds + 0.5)
    #expect(hlOverflow.segments.allSatisfy { near($0.duration, 12, 1e-6) })

    // An old saved Reel without `shotIDs` decodes and encodes unchanged (no `shotIDs` key written).
    let legacyCommit = UnifyCommit(files: [dupClip.url], options: dupBaseOpts)
    let legacyData = try encoder.encode(legacyCommit)
    let legacyJSON = try #require(String(data: legacyData, encoding: .utf8))
    #expect(!legacyJSON.contains("\"shotIDs\""))
    let legacyReopened = try JSONDecoder().decode(UnifyCommit.self, from: legacyData)
    #expect(legacyReopened == legacyCommit)
    #expect(try encoder.encode(legacyReopened) == legacyData)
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

    // Edit for Me leaves out rejects, blur, shake and copies, however far apart they were taken, and uses the rest even
    // when it isn't analysed. It opens on the best wide shot, ends on the best late one, and only claims what is known.
    func at(_ days: Double) -> Date { Date(timeIntervalSince1970: days * day) }
    func rated(_ item: UnifyItem, mark: MediaMark = .unmarked, stars: Int = 0, sharpness: Float = 0.8, composite: Float,
               blurry: Bool = false, faces: [CullFace] = [], vector: [Float]) -> UnifyEditCandidate {
        let cull = cullScore(sharpness: sharpness, composite: composite, blurry: blurry, faces: faces, vector: vector,
                             date: item.captureDate)
        return UnifyEditCandidate(item: item, mark: mark, stars: stars, cull: cull)
    }
    let goodFace = CullFace(boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.25, height: 0.3), captureQuality: 0.9,
                            eyesClosed: false)
    let dupBest = photo("dup-best", date: at(3))
    let dupCopy = photo("dup-copy", date: at(3.1))
    let opener = photo("opener", date: at(3.5))
    let burstBest = photo("burst-best", date: at(4))
    let burstCopy = photo("burst-copy", date: at(4.1))
    let faceEnd = photo("face-end", date: at(4.5))
    let unanalysed = photo("unanalysed", date: at(5))
    var shaky = UnifyEditCandidate(item: clip("shaky", duration: 6), mark: .pick, stars: 5)
    shaky.shake = Array(repeating: 0.9, count: 12)
    let pool: [UnifyEditCandidate] = [
        rated(photo("rejected", date: at(1)), mark: .reject, stars: 5, composite: 0.95, vector: [1, 0, 0, 0, 0, 0]),
        rated(photo("blurry", date: at(2)), stars: 5, composite: 0.9, blurry: true, vector: [0, 1, 0, 0, 0, 0]),
        shaky,
        rated(dupCopy, stars: 2, composite: 0.6, vector: [0, 0, 1, 0, 0, 0]),
        rated(dupBest, mark: .pick, stars: 5, composite: 0.86, vector: [0, 0, 1, 0, 0, 0]),
        rated(opener, mark: .pick, stars: 5, composite: 0.95, vector: [0, 0, 0, 1, 0, 0]),
        rated(burstCopy, stars: 1, composite: 0.5, vector: [0, 0, 0, 0, 1, 0.1]),
        rated(burstBest, stars: 4, composite: 0.78, vector: [0, 0, 0, 0, 1, 0]),
        UnifyEditCandidate(item: unanalysed),
        rated(faceEnd, mark: .pick, stars: 5, composite: 0.9, faces: [goodFace], vector: [0, 0, 0, 0, 0, 1]),
    ]
    var editOptions = UnifyOptions(style: .slideshow)
    editOptions.targetSeconds = 40
    let firstCut = try Unify.editForMe(pool, options: editOptions)
    let sameCut = try Unify.editForMe(pool, options: editOptions)
    #expect(firstCut == sameCut)
    #expect(firstCut.items.map(\.url) == [opener, dupBest, burstBest, unanalysed, faceEnd].map(\.url))
    let reasons: [String?] = ["Sharp, 5 stars", "Sharp, 5 stars", "Sharp, 4 stars", nil, "Sharp, faces, 5 stars"]
    #expect(firstCut.plan.segments.map(\.reason) == reasons)

    // Kept shots come through unchanged, copies of them stay out, and a second run settles on the same reel.
    let keptClip = clip("kept-clip", duration: 12)
    let keptPool = [UnifyEditCandidate(item: keptClip)] + pool
    editOptions.targetSeconds = 18
    editOptions.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 3, duration: 3.5), for: keptClip.url)
    editOptions.setShotSettings(UnifyShotSettings(kept: true, duration: 2.5), for: dupCopy.url)
    let keptCut = try Unify.editForMe(keptPool, options: editOptions)
    let kept = keptCut.plan.segments.filter(\.kept)
    #expect(kept.map(\.source) == [keptClip.url.path, dupCopy.url.path])
    #expect(kept.map(\.duration) == [3.5, 2.5] && kept.first?.sourceStart == 3)
    #expect(keptCut.items.count == 6 && !keptCut.items.contains { $0.url == dupBest.url })
    let secondCut = try Unify.editForMe(keptPool, options: keptCut.commit.options)
    #expect(secondCut == keptCut)

    // Afterwards the pacing controls set every shot that isn't kept, and other options leave the cut alone.
    let cutOptions = keptCut.commit.options
    var otherOption = cutOptions
    otherOption.fps = 24
    otherOption.releaseShots(ifPacingChangedFrom: cutOptions)
    #expect(otherOption.shots == cutOptions.shots && cutOptions.shots.count == 6)
    var paced = cutOptions
    paced.targetSeconds = nil
    paced.photoSeconds = 2
    paced.releaseShots(ifPacingChangedFrom: cutOptions)
    let pacedPlan = try Unify.plan(items: keptCut.items, options: paced)
    #expect(pacedPlan.segments.filter(\.kept).map(\.duration) == [3.5, 2.5])
    #expect(pacedPlan.segments.filter { !$0.kept }.allSatisfy { near($0.duration, 2) })
    var shorter = cutOptions
    shorter.targetSeconds = 12
    shorter.releaseShots(ifPacingChangedFrom: cutOptions)
    #expect(near(try Unify.plan(items: keptCut.items, options: shorter).duration, 12, 0.1))

    // A recording of the cut names its files, and one of the pacing change after it doesn't. Both replay exactly.
    let files = keptCut.items.map(\.url)
    let uncut = UnifyCommit(files: files, options: editOptions)
    let cutSteps = AutomationUnifyStep.capture(before: uncut, after: keptCut.commit, title: "Edit for Me")
    let cutStep = try #require(cutSteps.first)
    #expect(cutSteps.count == 1 && cutStep.namesFiles)
    #expect(try cutStep.applying(to: uncut) == keptCut.commit)
    let pacedCommit = UnifyCommit(files: files, options: paced)
    let paceSteps = AutomationUnifyStep.capture(before: keptCut.commit, after: pacedCommit, title: "Pace")
    let paceStep = try #require(paceSteps.first)
    #expect(paceSteps.count == 1 && !paceStep.namesFiles)
    #expect(try paceStep.applying(to: keptCut.commit) == pacedCommit)

    // A kept shot taken out of the reel is no longer kept, so the better copy takes its place.
    let removed = UnifyCommit(files: files.filter { $0 != dupCopy.url }, options: cutOptions)
    #expect(removed.options.shotSettings(for: dupCopy.url) == nil)
    let withoutCopy = try Unify.editForMe(keptPool, options: removed.options)
    #expect(withoutCopy.plan.segments.filter(\.kept).map(\.source) == [keptClip.url.path])
    #expect(withoutCopy.items.contains { $0.url == dupBest.url })
    #expect(!withoutCopy.items.contains { $0.url == dupCopy.url })

    // Order by date with a repeated recording and a corrected camera clock: the clock-corrected shot moves ahead,
    // the two shots of the repeated recording stay in filmed order, and their shot IDs travel with them.
    let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
    let sonyTime = baseTime.addingTimeInterval(3_600) // 10:00 on Sony
    let phoneRefTime = baseTime.addingTimeInterval(3_600 + 7_200) // 12:00 on iPhone (2 h fast)
    let matched = try CameraClocks().matching(
        reference: .init(date: sonyTime, make: "Sony", model: "ILCE-7CM2"),
        other: .init(date: phoneRefTime, make: "Apple", model: "iPhone 16 Pro")
    )
    let clocks = matched.clocks
    let sonyDate = clocks.corrected(sonyTime, make: "Sony", model: "ILCE-7CM2")
    let phoneDate = clocks.corrected(baseTime.addingTimeInterval(1_800 + 7_200), make: "Apple", model: "iPhone 16 Pro") // 09:30 corrected
    #expect(phoneDate < sonyDate)

    let repeatedClip = UnifyItem(
        url: URL(fileURLWithPath: "/media/sony-clip.mov"),
        kind: .clip, width: 1920, height: 1080, duration: 25, fps: 30, captureDate: sonyDate
    )
    let phonePhoto = photo("iphone-earlier", date: phoneDate)
    let replacementPhoto = photo("replacement", date: phoneDate)

    var clockDateOpts = UnifyOptions(style: .slideshow)
    clockDateOpts.order = .date
    clockDateOpts.transition = .cut
    clockDateOpts.targetSeconds = 20
    // Put the later Moment (14...19) in slot 0 under "shot:2" and the earlier Moment (2...7) in slot 2 under path.
    clockDateOpts.shotIDs = ["shot:2", phonePhoto.url.path, repeatedClip.url.path]
    clockDateOpts.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 14, duration: 5), forID: "shot:2")
    clockDateOpts.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 2, duration: 5), forID: repeatedClip.url.path)
    let clockItems = [repeatedClip, phonePhoto, repeatedClip]
    let clockDatePlan = try Unify.plan(items: clockItems, options: clockDateOpts)
    #expect(clockDatePlan.segments.compactMap(\.item) == [1, 2, 0])
    #expect(clockDatePlan.segments[0].source == phonePhoto.url.path)
    #expect(near(clockDatePlan.segments[1].sourceStart ?? -1, 2, 1e-6))
    #expect(near(clockDatePlan.segments[2].sourceStart ?? -1, 14, 1e-6))

    let swappedDate = Unify.applySwap(
        at: 0,
        to: UnifyShotAlternative(file: replacementPhoto.url.path, duration: 3),
        in: clockItems.map(\.url),
        options: clockDateOpts,
        plan: clockDatePlan
    )
    #expect(swappedDate.files == [replacementPhoto.url, repeatedClip.url, repeatedClip.url])
    #expect(swappedDate.options.shotIDs == [replacementPhoto.url.path, repeatedClip.url.path, "shot:2"])
    #expect(near(swappedDate.options.shotSettings(forID: repeatedClip.url.path)?.sourceStart ?? -1, 2, 1e-6))
    #expect(near(swappedDate.options.shotSettings(forID: "shot:2")?.sourceStart ?? -1, 14, 1e-6))

    var candLater = UnifyEditCandidate(item: repeatedClip)
    candLater.shotID = "shot:2"
    var candPhone = UnifyEditCandidate(item: phonePhoto)
    candPhone.shotID = phonePhoto.url.path
    var candEarlier = UnifyEditCandidate(item: repeatedClip)
    candEarlier.shotID = repeatedClip.url.path
    let clockEditCut = try Unify.editForMe([candLater, candPhone, candEarlier], options: clockDateOpts)
    #expect(clockEditCut.commit.files == [phonePhoto.url, repeatedClip.url, repeatedClip.url])
    #expect(clockEditCut.commit.options.shotIDs == [phonePhoto.url.path, repeatedClip.url.path, "shot:2"])
    #expect(near(clockEditCut.plan.segments[1].sourceStart ?? -1, 2, 1e-6))
    #expect(near(clockEditCut.plan.segments[2].sourceStart ?? -1, 14, 1e-6))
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

    // Edit for Me plays a saved Moment, and never stretches it to fill the reel.
    var cutOptions = UnifyOptions(style: .slideshow)
    cutOptions.maxClipSeconds = 4
    cutOptions.targetSeconds = 30
    func onlyShot(_ candidate: UnifyEditCandidate) throws -> UnifyPlan.Segment {
        let result = try Unify.editForMe([candidate], options: cutOptions)
        return try #require(result.plan.segments.first)
    }
    var withMoment = UnifyEditCandidate(item: clip("moment", duration: 20))
    withMoment.savedMoments = [10...13]
    let moment = try onlyShot(withMoment)
    #expect(near(moment.sourceStart ?? -1, 10) && near(moment.duration, 3) && moment.reason == "Saved Moment")

    // On a cut clip, what was found in the file moves to where it plays, and what was cut out is ignored.
    func filmed(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
    var edits = TimelineEdits()
    let didCut = edits.keepOnly(sourceRanges: [filmed(4)..<filmed(10)], sourceDuration: filmed(20))
    #expect(didCut)
    let time = try #require(UnifyEditedTime(timeline: edits, filmed: filmed(20), duration: 6))
    #expect(time.ranges(from: filmed(12), to: filmed(14)).isEmpty)
    #expect(time.times([filmed(2), filmed(8)]).count == 1)
    #expect(near(time.times([filmed(2), filmed(8)]).first ?? -1, 4, 1e-3))
    #expect(time.bins((0..<20).map { Float($0) }, seconds: 1) == [4, 5, 6, 7, 8, 9])
    #expect(UnifyEditedTime(timeline: edits, filmed: filmed(20), duration: 9) == nil)
    var cutClip = UnifyEditCandidate(item: clip("cut", duration: 6))
    cutClip.savedMoments = time.ranges(from: filmed(5), to: filmed(7))
    let movedMoment = try onlyShot(cutClip)
    #expect(near(movedMoment.sourceStart ?? -1, 1, 1e-3) && near(movedMoment.duration, 2, 1e-3))

    // Without one it plays the steady part with faces, or a suggested Moment. A clip nobody has analysed plays its
    // middle, and isn't called the best part.
    cutOptions.targetSeconds = 3
    var halfShaky = UnifyEditCandidate(item: clip("steady-half", duration: 10))
    halfShaky.shake = Array(repeating: 0.9, count: 10) + Array(repeating: 0.05, count: 10)
    halfShaky.faces = Array(repeating: 0, count: 10) + Array(repeating: 0.9, count: 10)
    let steady = try onlyShot(halfShaky)
    #expect((steady.sourceStart ?? 0) >= 5 && steady.reason == "Best part, steady, faces")
    var withSuggestion = UnifyEditCandidate(item: clip("suggested", duration: 20))
    withSuggestion.suggestedMoments = [12...15]
    let suggested = try onlyShot(withSuggestion)
    #expect(near(suggested.sourceStart ?? -1, 12, 0.01) && suggested.reason == "Best part")
    let unknown = try onlyShot(UnifyEditCandidate(item: clip("unknown", duration: 20)))
    #expect(near(unknown.sourceStart ?? -1, 8.5, 0.01) && unknown.reason == nil)

    // Flat audio (even slightly shorter than the video) and partially unmeasured shake never claim "Best part".
    let flatAudio = UnifyActivity(binSeconds: 0.25, levels: Array(repeating: 0.4, count: 40))
    let flatClip = UnifyEditCandidate(item: clip("flat", duration: 10.03, audio: true, activity: flatAudio))
    let flatResult = try onlyShot(flatClip)
    #expect(flatResult.reason == nil)
    var partialShake = UnifyEditCandidate(item: clip("partial-shake", duration: 10))
    partialShake.shake = Array(repeating: 0.4, count: 10) + Array(repeating: Float.nan, count: 10)
    let partialResult = try onlyShot(partialShake)
    #expect(partialResult.reason == nil)
    var badSignals = UnifyEditCandidate(item: clip("bad-signals", duration: 10))
    badSignals.cuts = [.nan, .infinity, -.infinity]
    badSignals.binSeconds = 0
    badSignals.shake = Array(repeating: 0.9, count: 10)
    let safeResult = try onlyShot(badSignals)
    #expect(safeResult.duration > 0)

    // A clip without a length is left out, and a kept clip of two frames ends where its file does.
    let blink = clip("blink", duration: 0.067)
    cutOptions.setShotSettings(UnifyShotSettings(kept: true, sourceStart: 0, duration: 3), for: blink.url)
    let tinyCut = try Unify.editForMe([clip("empty", duration: 0), blink].map { UnifyEditCandidate(item: $0) },
                                      options: cutOptions)
    #expect(tinyCut.items.map(\.url) == [blink.url])
    #expect(near(tinyCut.plan.segments.first?.duration ?? -1, 0.067))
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

    // Edit for Me keeps shot IDs aligned with their files when an unreadable file is dropped or the Reel is shuffled.
    let extraURL = dir.appending(path: "extra.png")
    let otherURL = dir.appending(path: "other.png")
    try ImageTestFixture.writeSolidPNG(to: extraURL)
    try ImageTestFixture.writeSolidPNG(to: otherURL)

    var dropOpts = UnifyOptions(style: .slideshow)
    dropOpts.transition = .cut
    dropOpts.targetSeconds = 12
    dropOpts.shotIDs = [goodURL.standardizedFileURL.path, badURL.standardizedFileURL.path, "shot:2"]
    dropOpts.setShotSettings(UnifyShotSettings(kept: true, duration: 4.5), forID: "shot:2")
    let dropSources = [goodURL, badURL, goodURL, extraURL].map { UnifySource(url: $0) }
    let dropPool = try await Unify.editForMePool(dropSources, reelCount: 3, options: dropOpts, evidence: [:])
    var dropMeasureOpts = dropOpts
    dropMeasureOpts.shotIDs = nil
    let dropMeasured = try await Unify.prepareCollectingIssues(dropPool.sources, options: dropMeasureOpts)
    let dropCut = try await Unify.editForMe(dropPool, items: dropMeasured.items, options: dropOpts, soundtrack: nil)
    let keptAfterDrop = dropCut.plan.segments.filter(\.kept)
    #expect(keptAfterDrop.count == 1)
    #expect(keptAfterDrop[0].source == goodURL.standardizedFileURL.path && near(keptAfterDrop[0].duration, 4.5, 1e-6))

    var shuffleSeed: UInt64 = 1
    while UnifyPlanner.playOrder(dates: [nil, nil, nil], order: .shuffle, seed: shuffleSeed)[0] != 1 {
        shuffleSeed += 1
    }
    var shuffleOpts = UnifyOptions(style: .slideshow)
    shuffleOpts.transition = .cut
    shuffleOpts.targetSeconds = 12
    shuffleOpts.order = .shuffle
    shuffleOpts.seed = shuffleSeed
    shuffleOpts.shotIDs = [goodURL.standardizedFileURL.path, otherURL.standardizedFileURL.path, "shot:2"]
    shuffleOpts.setShotSettings(UnifyShotSettings(kept: true, duration: 4.2), forID: goodURL.standardizedFileURL.path)
    let shuffleSources = [goodURL, otherURL, goodURL].map { UnifySource(url: $0) }
    let shufflePool = try await Unify.editForMePool(shuffleSources, reelCount: 3, options: shuffleOpts, evidence: [:])
    var shuffleMeasureOpts = shuffleOpts
    shuffleMeasureOpts.shotIDs = nil
    let shuffleMeasured = try await Unify.prepareCollectingIssues(shufflePool.sources, options: shuffleMeasureOpts)
    let shuffleCut = try await Unify.editForMe(shufflePool, items: shuffleMeasured.items, options: shuffleOpts, soundtrack: nil)
    let keptAfterShuffle = shuffleCut.plan.segments.filter(\.kept)
    #expect(keptAfterShuffle.count == 1)
    #expect(keptAfterShuffle[0].source == goodURL.standardizedFileURL.path && near(keptAfterShuffle[0].duration, 4.2, 1e-6))
}
