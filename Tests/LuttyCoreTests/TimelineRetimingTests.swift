import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import Testing

/// Titles, effects and motion keyframes stay on their footage when an edit moves it.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineRetimingTests {
    private let source = CMTime(value: 6, timescale: 1)

    /// Three two-second shots, A, B and C, with a title and an effect in each.
    private func threeShots(ripple: Bool = true) throws -> Grade {
        var grade = Grade()
        grade.timeline.rippleDelete = ripple
        for time in [2.0, 4.0] {
            let cut = grade.timeline.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        grade.textOverlays = [title("A", 0.5, 1.5), title("B", 2.5, 3.5), title("C", 4.5, 5.5), title("Always", nil, nil)]
        grade.videoFX = [effect(0.5, 1.5), effect(2.5, 3.5), effect(4.5, 5.5)]
        return grade
    }

    private func title(_ words: String, _ start: Double?, _ end: Double?) -> TextOverlay {
        var overlay = TextOverlay()
        overlay.content = words
        overlay.start = start
        overlay.end = end
        return overlay
    }

    private func effect(_ start: Double, _ end: Double) -> VideoFXSpan {
        VideoFXSpan(kind: .zoomPulse, intensityTrack: KeyframedTrack(keyframes: [
            Keyframe(time: start, value: 0.2, easing: .linear), Keyframe(time: end, value: 0.9, easing: .linear),
        ]), startTime: start, endTime: end)
    }

    private func shot(_ index: Int, in grade: Grade) throws -> UUID {
        let segments = grade.timeline.segments(sourceDuration: source)
        try #require(segments.indices.contains(index))
        return segments[index].id
    }

    private func titles(_ grade: Grade) -> [String] { grade.textOverlays.map { $0.content } }

    private func near(_ value: Double?, _ expected: Double) -> Bool {
        value.map { abs($0 - expected) < 1e-3 } ?? false
    }

    @Test func deletingAShotMovesWhatFollowsAndRemovesWhatWasOnIt() throws {
        let before = try threeShots()
        var after = before
        let deleted = after.deleteTimelineSegment(id: try shot(1, in: before), sourceDuration: 6)
        #expect(deleted)

        #expect(titles(after) == ["A", "C", "Always"])
        // Nothing moved under the first, so it isn't touched at all.
        #expect(after.textOverlays[0] == before.textOverlays[0])
        #expect(near(after.textOverlays[1].start, 2.5) && near(after.textOverlays[1].end, 3.5))
        #expect(after.textOverlays[2] == before.textOverlays[3])

        try #require(after.videoFX.count == 2)
        #expect(after.videoFX[0] == before.videoFX[0])
        #expect(after.videoFX[1].id == before.videoFX[2].id)
        #expect(near(after.videoFX[1].startTime, 2.5) && near(after.videoFX[1].endTime, 3.5))
        let times = after.videoFX[1].intensityTrack.keyframes.map { $0.time }
        let values = after.videoFX[1].intensityTrack.keyframes.map { $0.value }
        #expect(times.count == 2 && near(times.first, 2.5) && near(times.last, 3.5))
        #expect(values == [0.2, 0.9])
    }

    @Test func aTitleAcrossADeletedShotLosesOnlyThatPart() throws {
        var grade = try threeShots()
        grade.textOverlays = [title("Across", 1, 5)]
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        #expect(near(grade.textOverlays.first?.start, 1) && near(grade.textOverlays.first?.end, 3))
    }

    @Test func motionLooksTheSameEitherSideOfADeletedKeyframe() throws {
        var grade = try threeShots()
        let track = KeyframedTrack(keyframes: [
            Keyframe(time: 1, value: 1, easing: .linear), Keyframe(time: 3, value: 2, easing: .linear),
            Keyframe(time: 5, value: 1.4, easing: .linear),
        ])
        grade.clipMotion.scale = track
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        let moved = grade.clipMotion.scale
        #expect(near(moved.evaluate(at: 1, defaultValue: 0), 1))
        // The last of shot A and the first of shot C, as they were at 2 and 4 seconds.
        #expect(abs(moved.evaluate(at: 1.998, defaultValue: 0) - track.evaluate(at: 1.998, defaultValue: 0)) < 5e-3)
        #expect(near(moved.evaluate(at: 2, defaultValue: 0), track.evaluate(at: 4, defaultValue: 0)))
        #expect(near(moved.evaluate(at: 3, defaultValue: 0), 1.4))
    }

    /// Every sampled frame that is left has the value it had before the edit.
    private func looksTheSame(_ moved: KeyframedTrack, as track: KeyframedTrack, within tolerance: Double,
                              _ places: [(new: Double, old: Double)]) -> Bool {
        places.allSatisfy {
            abs(moved.evaluate(at: $0.new, defaultValue: 0) - track.evaluate(at: $0.old, defaultValue: 0)) <= tolerance
        }
    }

    @Test func aMoveAcrossADeletedShotKeepsItsPaceEitherSide() throws {
        var grade = try threeShots()
        let track = KeyframedTrack(keyframes: [
            Keyframe(time: 1, value: 0, easing: .linear), Keyframe(time: 5, value: 1, easing: .linear),
        ])
        grade.clipMotion.scale = track
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        let moved = grade.clipMotion.scale
        // Neither keyframe was on the deleted shot, but the join is no longer halfway between them.
        #expect(near(moved.evaluate(at: 1.9, defaultValue: 0), 0.225))
        #expect(near(moved.evaluate(at: 2, defaultValue: 0), 0.75))
        #expect(near(moved.evaluate(at: 2.5, defaultValue: 0), 0.875))
        // The two that were there, and one each side of the join.
        #expect(moved.keyframes.count == 4)
        #expect(Set(moved.keyframes.map { $0.id }).isSuperset(of: track.keyframes.map { $0.id }))
    }

    @Test(arguments: KeyframeEasing.allCases) func everyCurveKeepsItsShapeAcrossACut(_ easing: KeyframeEasing) throws {
        var grade = try threeShots()
        let track = KeyframedTrack(keyframes: [
            Keyframe(time: 0.5, value: 1, easing: easing), Keyframe(time: 1.2, value: 1.8, easing: easing),
            Keyframe(time: 5, value: 1.1, easing: easing), Keyframe(time: 5.8, value: 1.5, easing: easing),
        ])
        grade.clipMotion.scale = track
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        let first = stride(from: 0.05, to: 1.99, by: 0.05).map { (new: $0, old: $0) }
        let second = stride(from: 2.01, to: 3.99, by: 0.05).map { (new: $0, old: $0 + 2) }
        #expect(looksTheSame(grade.clipMotion.scale, as: track, within: 0.012, first + second))
        #expect(grade.clipMotion.scale.keyframes.count < 30)
    }

    @Test func aFreezeHoldsTheMoveAndThenCarriesOn() throws {
        var grade = try threeShots()
        let track = KeyframedTrack(keyframes: [
            Keyframe(time: 1, value: 0, easing: .linear), Keyframe(time: 5, value: 1, easing: .linear),
        ])
        grade.clipMotion.scale = track
        let hold = grade.insertTimelineFreezeFrame(at: CMTime(value: 3, timescale: 1),
                                                   duration: CMTime(value: 2, timescale: 1), sourceDuration: source)
        _ = try #require(hold)
        #expect(looksTheSame(grade.clipMotion.scale, as: track, within: 1e-3,
                             [(2, 2), (2.9, 2.9), (3.1, 3), (4, 3), (4.9, 3), (6, 4), (7, 5)]))
    }

    @Test func aFasterShotLeavesTheMoveAroundItAlone() throws {
        var grade = try threeShots()
        let track = KeyframedTrack(keyframes: [
            Keyframe(time: 1, value: 0, easing: .linear), Keyframe(time: 5, value: 1, easing: .linear),
        ])
        grade.clipMotion.scale = track
        let old = grade.timeline
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let changed = grade.timeline.setSpeed(segmentID: try shot(1, in: grade), rate: double, sourceDuration: source)
        #expect(changed)
        grade.keepTimedItemsInStep(from: old, sourceDuration: source)
        #expect(looksTheSame(grade.clipMotion.scale, as: track, within: 1e-3, [(1.5, 1.5), (2.5, 3), (3.5, 4.5), (4, 5)]))
    }

    @Test func aCurveNothingMovedUnderIsNotTouched() throws {
        var grade = try threeShots()
        let track = KeyframedTrack(keyframes: [Keyframe(time: 0.5, value: 1), Keyframe(time: 1.5, value: 2)])
        grade.clipMotion.scale = track
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        #expect(grade.clipMotion.scale == track)
    }

    @Test func aGapKeepsEverythingUntilItIsClosed() throws {
        let before = try threeShots(ripple: false)
        var gapped = before
        let deleted = gapped.deleteTimelineSegment(id: try shot(1, in: before), sourceDuration: 6)
        #expect(deleted)
        #expect(gapped.textOverlays == before.textOverlays)
        #expect(gapped.videoFX == before.videoFX)

        var closed = gapped
        closed.timeline.rippleDelete = true
        let gap = gapped.timeline.segments(sourceDuration: source).first { $0.isGap }
        let removed = closed.deleteTimelineSegment(id: try #require(gap).id, sourceDuration: 6)
        #expect(removed)
        #expect(titles(closed) == ["A", "C", "Always"])
        #expect(near(closed.textOverlays[1].start, 2.5))
        #expect(closed.videoFX.count == 2)
    }

    @Test func trimmingAStartMovesTheRestEarlier() throws {
        var grade = Grade()
        grade.timeline.rippleDelete = true
        grade.textOverlays = [title("Gone", 0.2, 0.8), title("Later", 3, 4)]
        let old = grade.timeline
        let cut = grade.timeline.split(at: 1, sourceDuration: 6.0)
        let kept = grade.timeline.dropShotPart(.start, atCut: try #require(cut), sourceDuration: 6)
        _ = try #require(kept)
        grade.keepTimedItemsInStep(from: old, sourceDuration: source)
        #expect(titles(grade) == ["Later"])
        #expect(near(grade.textOverlays.first?.start, 2) && near(grade.textOverlays.first?.end, 3))
    }

    @Test func aFasterShotSqueezesWhatIsOnIt() throws {
        var grade = try threeShots()
        let old = grade.timeline
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let changed = grade.timeline.setSpeed(segmentID: try shot(1, in: grade), rate: double, sourceDuration: source)
        #expect(changed)
        grade.keepTimedItemsInStep(from: old, sourceDuration: source)
        #expect(near(grade.textOverlays[1].start, 2.25) && near(grade.textOverlays[1].end, 2.75))
        #expect(near(grade.videoFX[1].startTime, 2.25) && near(grade.videoFX[1].endTime, 2.75))
        #expect(near(grade.videoFX[1].intensityTrack.keyframes.last?.time, 2.75))
        #expect(near(grade.textOverlays[2].start, 3.5) && near(grade.videoFX[2].startTime, 3.5))
    }

    @Test func aFreezePushesWhatFollowsLater() throws {
        var grade = try threeShots()
        let hold = grade.insertTimelineFreezeFrame(at: CMTime(value: 1, timescale: 1),
                                                   duration: CMTime(value: 2, timescale: 1), sourceDuration: source)
        _ = try #require(hold)
        #expect(near(grade.textOverlays[0].start, 0.5) && near(grade.textOverlays[0].end, 3.5))
        #expect(near(grade.videoFX[1].startTime, 4.5) && near(grade.videoFX[1].endTime, 5.5))
        #expect(near(grade.videoFX[1].intensityTrack.keyframes.first?.time, 4.5))
    }

    @Test func oneUndoPutsBackTheCutAndEverythingOnIt() throws {
        let url = URL(fileURLWithPath: "/tmp/keep-in-step.mov")
        var before = try threeShots()
        before.clipMotion.scale = KeyframedTrack(keyframes: [Keyframe(time: 3, value: 2)])
        var after = before
        let deleted = after.deleteTimelineSegment(id: try shot(1, in: before), sourceDuration: 6)
        #expect(deleted)

        var history = EditHistory()
        history.record([EditHistoryChange(media: url, before: before, after: after)], label: "Delete Shot 2", scope: .timeline)
        let undone = history.perform(.undo, scope: .timeline, current: { _ in after }, currentMark: { _ in .unmarked })
        let grades = try #require(undone).grades
        let restored = try #require(grades[url])
        #expect(restored.timeline == before.timeline)
        #expect(restored.textOverlays == before.textOverlays)
        #expect(restored.videoFX == before.videoFX)
        #expect(restored.clipMotion == before.clipMotion)
    }

    private func layer(_ name: String, _ start: Double?, _ end: Double?) -> StyleLayerDecision {
        StyleLayerDecision(name: name, styleKey: "warm", startTime: start, endTime: end)
    }

    private func spot(_ start: Double?, _ end: Double?) throws -> RetouchSpot {
        try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02, sourceOffset: CGPoint(x: 0.1, y: 0),
                        start: start, end: end)
    }

    private func patch(_ start: Double?, _ end: Double?) throws -> RetouchOperation {
        let corners = [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.6, y: 0.4), CGPoint(x: 0.5, y: 0.6)]
        return .patch(try RetouchPatch(contour: corners, sourceOffset: CGPoint(x: 0.1, y: 0), start: start, end: end))
    }

    /// Three shots with a style layer, a spot and a patch in each, and one of each with no times.
    private func gradedShots() throws -> Grade {
        var grade = try threeShots()
        grade.styleLayers = [layer("Always", nil, nil), layer("A", 0.5, 1.5), layer("B", 2.5, 3.5), layer("C", 4.5, 5.5)]
        grade.retouch = [try spot(nil, nil), try spot(0.5, 1.5), try spot(2.5, 3.5), try spot(4.5, nil)]
        grade.retouchOperations = [try patch(nil, nil), try patch(0.5, 1.5), try patch(2.5, 3.5), try patch(4.5, 5.5)]
        return grade
    }

    @Test func styleLayersAndRetouchingFollowTheirFootage() throws {
        let before = try gradedShots()
        var after = before
        let deleted = after.deleteTimelineSegment(id: try shot(1, in: before), sourceDuration: 6)
        #expect(deleted)

        #expect(after.styleLayers.map { $0.name } == ["Always", "A", "C"])
        #expect(Array(after.styleLayers.prefix(2)) == Array(before.styleLayers.prefix(2)))
        #expect(near(after.styleLayers.last?.startTime, 2.5) && near(after.styleLayers.last?.endTime, 3.5))

        #expect(after.retouch.map { $0.id } == [0, 1, 3].map { before.retouch[$0].id })
        #expect(Array(after.retouch.prefix(2)) == Array(before.retouch.prefix(2)))
        #expect(near(after.retouch.last?.start, 2.5) && after.retouch.last?.end == nil)

        #expect(after.retouchOperations.map { $0.id } == [0, 1, 3].map { before.retouchOperations[$0].id })
        #expect(Array(after.retouchOperations.prefix(2)) == Array(before.retouchOperations.prefix(2)))
        #expect(near(after.retouchOperations.last?.start, 2.5) && near(after.retouchOperations.last?.end, 3.5))
    }

    @Test func aFasterShotSqueezesItsStyleLayerAndRetouching() throws {
        var grade = try gradedShots()
        let old = grade.timeline
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let changed = grade.timeline.setSpeed(segmentID: try shot(1, in: grade), rate: double, sourceDuration: source)
        #expect(changed)
        grade.keepTimedItemsInStep(from: old, sourceDuration: source)
        #expect(near(grade.styleLayers[2].startTime, 2.25) && near(grade.styleLayers[2].endTime, 2.75))
        #expect(near(grade.retouch[2].start, 2.25) && near(grade.retouch[2].end, 2.75))
        #expect(near(grade.retouchOperations[3].start, 3.5) && near(grade.retouchOperations[3].end, 4.5))
    }

    @Test func oneUndoPutsBackStyleLayersAndRetouching() throws {
        let url = URL(fileURLWithPath: "/tmp/keep-in-step.mov")
        let before = try gradedShots()
        var after = before
        let deleted = after.deleteTimelineSegment(id: try shot(1, in: before), sourceDuration: 6)
        #expect(deleted)
        var history = EditHistory()
        history.record([EditHistoryChange(media: url, before: before, after: after)], label: "Delete Shot 2", scope: .timeline)
        let undone = history.perform(.undo, scope: .timeline, current: { _ in after }, currentMark: { _ in .unmarked })
        let grades = try #require(undone).grades
        let restored = try #require(grades[url])
        #expect(restored.timeline == before.timeline)
        #expect(restored.styleLayers == before.styleLayers)
        #expect(restored.retouch == before.retouch)
        #expect(restored.retouchOperations == before.retouchOperations)
    }

    @Test func aReelCoverWithNoSourceFrameMovesWithTheClip() throws {
        var grade = try threeShots()
        let chosen = ReelCover(timeSeconds: 5, sourceTimeSeconds: 5)
        let unsourced = ReelCover(timeSeconds: 5)
        let old = grade.timeline
        grade.reelCover = unsourced
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        #expect(near(grade.reelCover?.timeSeconds, 3))
        // A cover with a source frame finds it without help.
        let map = TimelineRetimingMap(from: old, to: grade.timeline, sourceDuration: source)
        #expect(map.remap(chosen) == chosen)
        #expect(near(chosen.resolvedTime(in: grade.timeline, sourceDuration: 6).editedSeconds, 3))
    }

    /// The edits the CLI's cut and delete actions share with the app.
    @Test func cutsAndDeletesKeepShotGradesWithTheirShots() throws {
        var grade = try threeShots()
        let delta = try ShotPictureDelta(offsets: [.exposure: 0.5])
        let middle = try shot(1, in: grade)
        let section = grade.timeline.segments(sourceDuration: source)[1].sectionID
        try grade.shotGrades.setPictureDelta(delta, for: section)
        let cut = grade.splitTimeline(at: 3, sourceDuration: 6.0)
        _ = try #require(cut)
        let sections = grade.timeline.segments(sourceDuration: source).map { $0.sectionID }
        #expect(sections.map { grade.shotGrades.pictureDelta(for: $0) } == [nil, delta, delta, nil])

        let deleted = grade.deleteTimelineSegment(id: middle, sourceDuration: 6)
        #expect(deleted)
        #expect(grade.shotGrades.count == 1 && grade.shotGrades[section] == nil)
    }

    @Test func onlyThingsWithTimesCountAsTimed() throws {
        var grade = Grade()
        grade.textOverlays = [title("Always", nil, nil)]
        #expect(!grade.hasTimedItems)
        grade.clipMotion.opacity = KeyframedTrack(keyframes: [Keyframe(time: 1, value: 0.5)])
        #expect(grade.hasTimedItems)

        var graded = Grade()
        graded.styleLayers = [layer("Always", nil, nil)]
        graded.retouch = [try spot(nil, nil)]
        #expect(!graded.hasTimedItems)
        graded.retouch = [try spot(1, nil)]
        #expect(graded.hasTimedItems)
    }
}

/// Every click cuts, however quickly they come.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineCutQueueTests {
    private let file = URL(fileURLWithPath: "/tmp/queue.mov")
    private let source = CMTime(value: 6, timescale: 1)

    @Test func cutsAreMadeInOrderAndNoneIsDropped() {
        var queue = TimelineCutQueue()
        let timeline = TimelineEdits()
        let first = queue.add(.init(file: file, time: 1, timeline: timeline))
        let second = queue.add(.init(file: file, time: 2, timeline: timeline))
        #expect(first && !second)
        let made = [queue.next()?.time, queue.next()?.time]
        #expect(made == [1, 2])

        // One more arrives while the last is being made, then the work ends.
        let third = queue.add(.init(file: file, time: 3, timeline: timeline))
        #expect(!third)
        let last = queue.next()?.time
        let none = queue.next()
        #expect(last == 3 && none == nil)
        let restarts = queue.add(.init(file: file, time: 4, timeline: timeline))
        #expect(restarts)
    }

    @Test func clearingSaysHowManyWereWaiting() {
        var queue = TimelineCutQueue()
        for time in [1.0, 2.0, 3.0] { _ = queue.add(.init(file: file, time: time, timeline: TimelineEdits())) }
        _ = queue.next()
        let dropped = queue.clear()
        let next = queue.next()
        #expect(dropped == 2 && next == nil)
    }

    @Test func aWaitingCutFollowsTheFootageThatWasClicked() throws {
        var clicked = TimelineEdits()
        clicked.rippleDelete = true
        for time in [2.0, 4.0] {
            let cut = clicked.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        var current = clicked
        let middle = clicked.segments(sourceDuration: source)[1].id
        let deleted = current.delete(segmentID: middle, sourceDuration: 6)
        #expect(deleted)

        let later = TimelineCutQueue.Cut(file: file, time: 5, timeline: clicked)
        #expect(later.time(on: clicked, sourceDuration: source) == 5)
        let moved = try #require(later.time(on: current, sourceDuration: source))
        #expect(abs(moved - 3) < 1e-6)
        let gone = TimelineCutQueue.Cut(file: file, time: 3, timeline: clicked)
        #expect(gone.time(on: current, sourceDuration: source) == nil)
    }
}
