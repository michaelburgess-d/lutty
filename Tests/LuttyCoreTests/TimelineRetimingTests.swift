import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyTestSupport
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

    private func expectTimes(_ start: Double?, _ end: Double?, _ expected: (start: Double?, end: Double?), _ item: String,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        for (value, wanted, name) in [(start, expected.start, "start"), (end, expected.end, "end")] {
            let matches = wanted.map { near(value, $0) } ?? (value == nil)
            #expect(matches, "\(item): \(name) is \(String(describing: value)), not \(String(describing: wanted))",
                    sourceLocation: sourceLocation)
        }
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
    private func gradedShots(ripple: Bool = true) throws -> Grade {
        var grade = try threeShots(ripple: ripple)
        grade.styleLayers = [layer("Always", nil, nil), layer("A", 0.5, 1.5), layer("B", 2.5, 3.5), layer("C", 4.5, 5.5)]
        grade.retouch = [try spot(nil, nil), try spot(0.5, 1.5), try spot(2.5, 3.5), try spot(4.5, nil)]
        grade.retouchOperations = [try patch(nil, nil), try patch(0.5, 1.5), try patch(2.5, 3.5), try patch(4.5, 5.5)]
        grade.audio.voiceReplacements = [
            VoiceReplacement(start: 0.5, end: 1.5, sourcePath: "/takes/a.wav"),
            VoiceReplacement(start: 2.5, end: 3.5, sourcePath: "/takes/b.wav"),
            VoiceReplacement(start: 4.5, end: 5.5, sourcePath: "/takes/c.wav", sourceStart: 0.25, gainDB: -1.5),
        ]
        grade.pictureReplacements = [
            PictureReplacement(start: 0.5, end: 1.5, sourcePath: "/takes/a.mov"),
            PictureReplacement(start: 2.5, end: 3.5, sourcePath: "/takes/b.mov"),
            PictureReplacement(start: 4.5, end: 5.5, sourcePath: "/takes/c.mov", sourceStart: 0.25),
        ]
        return grade
    }

    @Test(arguments: [false, true])
    func deletingAShotMovesWhatFollowsAndRemovesWhatWasOnIt(leavingAGapFirst: Bool) throws {
        var before = try gradedShots(ripple: !leavingAGapFirst)
        before.reelCover = ReelCover(timeSeconds: 5)
        var after = before
        let middle = try shot(1, in: before)
        let deleted = after.deleteTimelineSegment(id: middle, sourceDuration: 6)
        #expect(deleted)
        if leavingAGapFirst {
            // Nothing moves until the gap is closed.
            #expect(after.textOverlays == before.textOverlays && after.videoFX == before.videoFX)
            #expect(after.styleLayers == before.styleLayers && after.reelCover == before.reelCover)
            #expect(after.retouch == before.retouch && after.retouchOperations == before.retouchOperations)
            #expect(after.audio.voiceReplacements == before.audio.voiceReplacements)
            #expect(after.pictureReplacements == before.pictureReplacements)
            let gap = after.timeline.segments(sourceDuration: source).first { $0.isGap }
            after.timeline.rippleDelete = true
            let closed = after.deleteTimelineSegment(id: try #require(gap).id, sourceDuration: 6)
            #expect(closed)
        }

        try #require(titles(after) == ["A", "C", "Always"])
        // Nothing moved under the first, so it isn't touched at all.
        #expect(after.textOverlays[0] == before.textOverlays[0])
        expectTimes(after.textOverlays[1].start, after.textOverlays[1].end, (2.5, 3.5), "title C")
        #expect(after.textOverlays[2] == before.textOverlays[3])

        try #require(after.videoFX.count == 2)
        #expect(after.videoFX[0] == before.videoFX[0])
        #expect(after.videoFX[1].id == before.videoFX[2].id)
        expectTimes(after.videoFX[1].startTime, after.videoFX[1].endTime, (2.5, 3.5), "effect C")
        let keyframes = after.videoFX[1].intensityTrack.keyframes
        #expect(keyframes.map { $0.value } == [0.2, 0.9])
        expectTimes(keyframes.first?.time, keyframes.last?.time, (2.5, 3.5), "effect C keyframes")

        try #require(after.styleLayers.map { $0.name } == ["Always", "A", "C"])
        #expect(Array(after.styleLayers.prefix(2)) == Array(before.styleLayers.prefix(2)))
        expectTimes(after.styleLayers[2].startTime, after.styleLayers[2].endTime, (2.5, 3.5), "style layer C")

        try #require(after.retouch.map { $0.id } == [0, 1, 3].map { before.retouch[$0].id })
        #expect(Array(after.retouch.prefix(2)) == Array(before.retouch.prefix(2)))
        expectTimes(after.retouch[2].start, after.retouch[2].end, (2.5, nil), "spot C")

        try #require(after.retouchOperations.map { $0.id } == [0, 1, 3].map { before.retouchOperations[$0].id })
        #expect(Array(after.retouchOperations.prefix(2)) == Array(before.retouchOperations.prefix(2)))
        expectTimes(after.retouchOperations[2].start, after.retouchOperations[2].end, (2.5, 3.5), "patch C")

        try #require(after.audio.voiceReplacements.count == 2)
        #expect(after.audio.voiceReplacements[0] == before.audio.voiceReplacements[0])
        #expect(after.audio.voiceReplacements[1].id == before.audio.voiceReplacements[2].id)
        expectTimes(after.audio.voiceReplacements[1].start, after.audio.voiceReplacements[1].end, (2.5, 3.5), "voice replacement C")
        #expect(near(after.audio.voiceReplacements[1].sourceStart, 0.25))

        try #require(after.pictureReplacements.count == 2)
        #expect(after.pictureReplacements[0] == before.pictureReplacements[0])
        #expect(after.pictureReplacements[1].id == before.pictureReplacements[2].id)
        expectTimes(after.pictureReplacements[1].start, after.pictureReplacements[1].end, (2.5, 3.5), "picture replacement C")
        #expect(near(after.pictureReplacements[1].sourceStart, 0.25))

        // Deleting the leading part of a replacement advances sourceStart so the remaining passage stays aligned.
        var trimmed = Grade()
        trimmed.timeline.rippleDelete = true
        let trimSplit = trimmed.timeline.split(at: 2.0, sourceDuration: 6.0)
        _ = try #require(trimSplit)
        trimmed.audio.voiceReplacements = [VoiceReplacement(start: 1.0, end: 5.0, sourcePath: "/takes/long.wav", sourceStart: 0.2)]
        trimmed.pictureReplacements = [PictureReplacement(start: 1.0, end: 5.0, sourcePath: "/takes/long.mov", sourceStart: 0.2)]
        let leadingShot = try shot(0, in: trimmed)
        let deletedLeading = trimmed.deleteTimelineSegment(id: leadingShot, sourceDuration: 6)
        #expect(deletedLeading)
        try #require(trimmed.audio.voiceReplacements.count == 1)
        expectTimes(trimmed.audio.voiceReplacements[0].start, trimmed.audio.voiceReplacements[0].end, (0.0, 3.0), "trimmed voice")
        #expect(near(trimmed.audio.voiceReplacements[0].sourceStart, 1.2))
        try #require(trimmed.pictureReplacements.count == 1)
        expectTimes(trimmed.pictureReplacements[0].start, trimmed.pictureReplacements[0].end, (0.0, 3.0), "trimmed screen")
        #expect(near(trimmed.pictureReplacements[0].sourceStart, 1.2))

        // One that loses its middle becomes two, so what follows the cut keeps the part of the take it had.
        var spanning = try threeShots()
        spanning.audio.voiceReplacements = [VoiceReplacement(start: 1.0, end: 5.0, sourcePath: "/takes/long.wav", sourceStart: 0.2)]
        spanning.pictureReplacements = [PictureReplacement(start: 1.0, end: 5.0, sourcePath: "/takes/long.mov", sourceStart: 0.2)]
        var cut = spanning
        let cutMiddle = cut.deleteTimelineSegment(id: try shot(1, in: cut), sourceDuration: 6)
        #expect(cutMiddle)
        try #require(cut.audio.voiceReplacements.count == 2 && cut.pictureReplacements.count == 2)
        #expect(cut.pictureReplacements[0].id == spanning.pictureReplacements[0].id)
        #expect(cut.pictureReplacements[0].id != cut.pictureReplacements[1].id)
        expectTimes(cut.audio.voiceReplacements[0].start, cut.audio.voiceReplacements[0].end, (1, 2), "voice before the cut")
        expectTimes(cut.audio.voiceReplacements[1].start, cut.audio.voiceReplacements[1].end, (2, 3), "voice after the cut")
        #expect(near(cut.audio.voiceReplacements[1].sourceStart, 3.2))
        expectTimes(cut.pictureReplacements[0].start, cut.pictureReplacements[0].end, (1, 2), "screen before the cut")
        expectTimes(cut.pictureReplacements[1].start, cut.pictureReplacements[1].end, (2, 3), "screen after the cut")
        #expect(near(cut.pictureReplacements[1].sourceStart, 3.2))

        // A new freeze stays covered by the screen, and is left silent by the voice. What follows it stays in step.
        var held = spanning
        let inserted = held.timeline.insertFreezeFrame(at: CMTime(value: 3, timescale: 1), duration: CMTime(value: 1, timescale: 1),
                                                       sourceDuration: source)
        #expect(inserted != nil)
        held.keepTimedItemsInStep(from: spanning.timeline, sourceDuration: source)
        try #require(held.audio.voiceReplacements.count == 2 && held.pictureReplacements.count == 2)
        expectTimes(held.audio.voiceReplacements[0].start, held.audio.voiceReplacements[0].end, (1, 3), "voice before the freeze")
        expectTimes(held.audio.voiceReplacements[1].start, held.audio.voiceReplacements[1].end, (4, 6), "voice after the freeze")
        expectTimes(held.pictureReplacements[0].start, held.pictureReplacements[0].end, (1, 4), "screen over the freeze")
        expectTimes(held.pictureReplacements[1].start, held.pictureReplacements[1].end, (4, 6), "screen after the freeze")
        #expect(near(held.audio.voiceReplacements[1].sourceStart, 2.2) && near(held.pictureReplacements[1].sourceStart, 2.2))

        // A freeze on the first replaced frame holds the replacement, and what follows still starts where it did.
        var heldFirst = spanning
        let insertedFirst = heldFirst.timeline.insertFreezeFrame(at: CMTime(value: 1, timescale: 1), duration: CMTime(value: 1, timescale: 1),
                                                                 sourceDuration: source)
        #expect(insertedFirst != nil)
        heldFirst.keepTimedItemsInStep(from: spanning.timeline, sourceDuration: source)
        #expect(heldFirst.pictureReplacements.map(\.start) == [1, 2] && heldFirst.pictureReplacements.map(\.end) == [2, 6])
        #expect(heldFirst.pictureReplacements.map(\.sourceStart) == [0.2, 0.2])
        #expect(heldFirst.audio.voiceReplacements.map(\.start) == [2] && heldFirst.audio.voiceReplacements.map(\.sourceStart) == [0.2])

        // After a shot that now plays faster, the take is where it was.
        var faster = spanning
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let didSpeedUp = faster.timeline.setSpeed(segmentID: try shot(0, in: faster), rate: double,
                                                  sourceDuration: source)
        #expect(didSpeedUp)
        faster.keepTimedItemsInStep(from: spanning.timeline, sourceDuration: source)
        #expect(faster.pictureReplacements.map(\.start) == [0.5, 1] && faster.pictureReplacements.map(\.end) == [1, 4])
        #expect(near(faster.pictureReplacements.last?.sourceStart, 1.2))

        // A frame or two left beside a cut stays covered, though it is too short for a replacement of its own.
        for (start, end) in [(1.96, 5.0), (1.0, 4.04)] {
            var sliver = try threeShots()
            sliver.pictureReplacements = [PictureReplacement(start: start, end: end, sourcePath: "/takes/long.mov", sourceStart: 0.2)]
            let cutSliver = sliver.deleteTimelineSegment(id: try shot(1, in: sliver), sourceDuration: 6)
            #expect(cutSliver)
            expectTimes(sliver.pictureReplacements.first?.start, sliver.pictureReplacements.last?.end, (start, end - 2), "sliver")
            #expect(sliver.pictureReplacements.count == 1 && sliver.pictureReplacements.allSatisfy(\.isValid))
        }

        // Overlapping picture replacements let the newer one win; fit reports length, black-bar, and stabilisation notices.
        var overlap = Grade()
        overlap.setPictureReplacement(PictureReplacement(start: 1.0, end: 2.0, sourcePath: "/takes/old.mov"))
        overlap.setPictureReplacement(PictureReplacement(start: 1.5, end: 2.5, sourcePath: "/takes/new.mov"))
        #expect(overlap.pictureReplacements.map(\.sourcePath) == ["/takes/new.mov"])
        let shortBoxed = PictureReplacement.Fit.evaluate(
            sourceDuration: 0.5, rangeDuration: 1.0,
            sourceSize: CGSize(width: 36, height: 36), clipSize: CGSize(width: 64, height: 36)
        )
        #expect(shortBoxed.addsBlackBars && shortBoxed.differenceSeconds < -0.4)
        #expect(shortBoxed.notice?.contains("held") == true && shortBoxed.notice?.contains("Black bars") == true)
        #expect(shortBoxed.notice?.contains("Stabilisation") != true)
        let stabilisedFit = PictureReplacement.Fit.evaluate(
            sourceDuration: 1.0, rangeDuration: 1.0,
            sourceSize: CGSize(width: 64, height: 36), clipSize: CGSize(width: 64, height: 36),
            isStabilised: true
        )
        #expect(stabilisedFit.notice?.contains("Stabilisation") == true)

        // Sub-millisecond edge tolerance keeps 29.97 fps frame boundaries consistent across preview and export.
        let ntsc = PictureReplacement(start: 30.0 * 1001.0 / 30_000.0, end: 60.0 * 1001.0 / 30_000.0, sourcePath: "/takes/a.mov")
        #expect(!ntsc.contains(editedTime: 29.0 * 1001.0 / 30_000.0))
        #expect(ntsc.contains(editedTime: ntsc.start - 0.0002))
        #expect(ntsc.contains(editedTime: 59.0 * 1001.0 / 30_000.0))
        #expect(!ntsc.contains(editedTime: ntsc.end - 0.0002))

        // Leaving titles behind (includeOverlays: false) must still move picture and voice replacements with their footage.
        var overlaysOff = before
        overlaysOff.timeline.rippleDelete = true
        let oldTimeline = overlaysOff.timeline
        let deletedMiddle = overlaysOff.timeline.delete(segmentID: middle, sourceDuration: 6)
        #expect(deletedMiddle)
        overlaysOff.keepTimedItemsInStep(from: oldTimeline, sourceDuration: source, includeOverlays: false)
        #expect(overlaysOff.textOverlays == before.textOverlays)
        try #require(overlaysOff.pictureReplacements.count == 2)
        expectTimes(overlaysOff.pictureReplacements[1].start, overlaysOff.pictureReplacements[1].end, (2.5, 3.5), "picture without overlays")
        try #require(overlaysOff.audio.voiceReplacements.count == 2)
        expectTimes(overlaysOff.audio.voiceReplacements[1].start, overlaysOff.audio.voiceReplacements[1].end, (2.5, 3.5), "voice without overlays")

        // Copy Edits must never carry a replacement to a different file, nor wipe the target's own replacements.
        let copied = try PortableEditRecipe(copyingEditsFrom: before, groups: [.audio])
        var target = Grade()
        let targetOwn = VoiceReplacement(start: 0.5, end: 1.0, sourcePath: "/takes/target.wav")
        let targetScreen = PictureReplacement(start: 0.5, end: 1.0, sourcePath: "/takes/target.mov")
        target.audio.voiceReplacements = [targetOwn]
        target.pictureReplacements = [targetScreen]
        let pasted = try copied.applying(to: target, groups: [.audio], availableStyles: [:])
        #expect(pasted.audio.voiceReplacements == [targetOwn])
        #expect(pasted.pictureReplacements == [targetScreen])

        // A cover with no source frame moves with the clip. One with a source frame finds it without help.
        #expect(near(after.reelCover?.timeSeconds, 3))
        let sourced = ReelCover(timeSeconds: 5, sourceTimeSeconds: 5)
        let map = TimelineRetimingMap(from: before.timeline, to: after.timeline, sourceDuration: source)
        #expect(map.remap(sourced) == sourced)
        #expect(near(sourced.resolvedTime(in: after.timeline, sourceDuration: 6).editedSeconds, 3))
    }

    /// Times where the edited move must look as it did at another time before the edit.
    private func expectSameLook(_ moved: KeyframedTrack, as track: KeyframedTrack, within tolerance: Double,
                                _ label: String, from start: Double, to end: Double, oldTime: (Double) -> Double) {
        for time in stride(from: start, to: end, by: 0.05) {
            let value = moved.evaluate(at: time, defaultValue: 0)
            let wanted = track.evaluate(at: oldTime(time), defaultValue: 0)
            #expect(abs(value - wanted) <= tolerance, "\(label) at \(time) s: \(value), not \(wanted)")
        }
    }

    @Test(arguments: KeyframeEasing.allCases) func everyCurveKeepsItsShapeAcrossACut(_ easing: KeyframeEasing) throws {
        func track(_ points: [(Double, Double)]) -> KeyframedTrack {
            KeyframedTrack(keyframes: points.map { Keyframe(time: $0.0, value: $0.1, easing: easing) })
        }
        let tolerance = easing == .linear ? 1e-3 : 0.012
        let tracks = [
            "keyframes outside the middle shot": track([(0.5, 1), (1.2, 1.8), (5, 1.1), (5.8, 1.5)]),
            "a keyframe on the middle shot": track([(1, 1), (3, 2), (5, 1.4)]),
        ]
        for (name, track) in tracks {
            var grade = try threeShots()
            grade.clipMotion.scale = track
            let middle = try shot(1, in: grade)

            var deleted = grade
            let didDelete = deleted.deleteTimelineSegment(id: middle, sourceDuration: 6)
            #expect(didDelete)
            var moved = deleted.clipMotion.scale
            expectSameLook(moved, as: track, within: tolerance, "\(name), deleted", from: 0.05, to: 1.96) { $0 }
            expectSameLook(moved, as: track, within: tolerance, "\(name), deleted", from: 2.01, to: 3.99) { $0 + 2 }
            #expect(moved.keyframes.count < 30)

            var frozen = grade
            let hold = frozen.insertTimelineFreezeFrame(at: CMTime(value: 3, timescale: 1),
                                                        duration: CMTime(value: 2, timescale: 1), sourceDuration: source)
            #expect(hold != nil)
            moved = frozen.clipMotion.scale
            expectSameLook(moved, as: track, within: tolerance, "\(name), frozen", from: 0.05, to: 2.96) { $0 }
            expectSameLook(moved, as: track, within: tolerance, "\(name), frozen", from: 3.01, to: 4.96) { _ in 3 }
            expectSameLook(moved, as: track, within: tolerance, "\(name), frozen", from: 5.01, to: 7.99) { $0 - 2 }

            var faster = grade
            try doubleTheSpeed(of: middle, in: &faster)
            moved = faster.clipMotion.scale
            expectSameLook(moved, as: track, within: tolerance, "\(name), faster", from: 0.05, to: 1.96) { $0 }
            expectSameLook(moved, as: track, within: tolerance, "\(name), faster", from: 2.01, to: 2.96) { 2 * $0 - 2 }
            expectSameLook(moved, as: track, within: tolerance, "\(name), faster", from: 3.01, to: 4.99) { $0 + 1 }
        }

        // A straight move needs only its own keyframes and one each side of the join.
        if easing == .linear {
            var grade = try threeShots()
            let move = track([(1, 0), (5, 1)])
            grade.clipMotion.scale = move
            let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
            #expect(deleted)
            #expect(grade.clipMotion.scale.keyframes.count == 4)
            #expect(Set(grade.clipMotion.scale.keyframes.map { $0.id }).isSuperset(of: move.keyframes.map { $0.id }))
        }

        // A curve with no moved footage under it isn't rewritten.
        var grade = try threeShots()
        let early = track([(0.5, 1), (1.5, 2)])
        grade.clipMotion.scale = early
        let deleted = grade.deleteTimelineSegment(id: try shot(1, in: grade), sourceDuration: 6)
        #expect(deleted)
        #expect(grade.clipMotion.scale == early)
    }

    private func doubleTheSpeed(of shot: UUID, in grade: inout Grade) throws {
        let old = grade.timeline
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let changed = grade.timeline.setSpeed(segmentID: shot, rate: double, sourceDuration: source)
        try #require(changed)
        grade.keepTimedItemsInStep(from: old, sourceDuration: source)
    }

    @Test func aFasterShotSqueezesWhatIsOnIt() throws {
        let before = try gradedShots()
        var grade = before
        try doubleTheSpeed(of: try shot(1, in: grade), in: &grade)
        expectTimes(grade.textOverlays[1].start, grade.textOverlays[1].end, (2.25, 2.75), "title B")
        expectTimes(grade.videoFX[1].startTime, grade.videoFX[1].endTime, (2.25, 2.75), "effect B")
        #expect(near(grade.videoFX[1].intensityTrack.keyframes.last?.time, 2.75))
        expectTimes(grade.styleLayers[2].startTime, grade.styleLayers[2].endTime, (2.25, 2.75), "style layer B")
        expectTimes(grade.retouch[2].start, grade.retouch[2].end, (2.25, 2.75), "spot B")
        expectTimes(grade.textOverlays[2].start, grade.textOverlays[2].end, (3.5, 4.5), "title C")
        expectTimes(grade.videoFX[2].startTime, grade.videoFX[2].endTime, (3.5, 4.5), "effect C")
        expectTimes(grade.retouchOperations[3].start, grade.retouchOperations[3].end, (3.5, 4.5), "patch C")

        // One undo puts back the speed and everything that moved with it.
        let file = URL(fileURLWithPath: "/tmp/retimed.mov")
        var history = EditHistory()
        history.record([EditHistoryChange(media: file, before: before, after: grade)], label: "Speed", scope: .timeline)
        let changed = grade
        let undone = history.perform(.undo, scope: .timeline, current: { _ in changed }, currentMark: { _ in .unmarked })
        let restored = try #require(undone?.grades[file])
        #expect(restored.timeline == before.timeline && restored.textOverlays == before.textOverlays)
        #expect(restored.videoFX == before.videoFX && restored.styleLayers == before.styleLayers)
        #expect(restored.retouch == before.retouch && restored.retouchOperations == before.retouchOperations)
    }

    @Test func titleTimesFollowEachKindOfTimelineEdit() throws {
        typealias Span = (start: Double?, end: Double?)
        let half = try #require(RationalRate(numerator: 1, denominator: 2))

        /// Applies `edit` to `timeline` and checks where each title ends up. An expected nil means the title has gone.
        func check(_ name: String, on timeline: TimelineEdits, _ expected: [(old: Span, new: Span?)],
                   sourceLocation: SourceLocation = #_sourceLocation,
                   edit: (inout TimelineEdits) throws -> Bool) throws -> TimelineEdits {
            var grade = Grade()
            grade.timeline = timeline
            grade.textOverlays = expected.indices.map { title("\($0)", expected[$0].old.start, expected[$0].old.end) }
            let edited = try edit(&grade.timeline)
            try #require(edited, "\(name) changed nothing", sourceLocation: sourceLocation)
            grade.keepTimedItemsInStep(from: timeline, sourceDuration: source)
            for (index, item) in expected.enumerated() {
                let moved = grade.textOverlays.first { $0.content == "\(index)" }
                guard let new = item.new else {
                    #expect(moved == nil, "\(name): title \(index) is still there", sourceLocation: sourceLocation)
                    continue
                }
                let found = try #require(moved, "\(name): title \(index) has gone", sourceLocation: sourceLocation)
                expectTimes(found.start, found.end, new, "\(name), title \(index)", sourceLocation: sourceLocation)
            }
            return grade.timeline
        }
        func firstShot(_ timeline: TimelineEdits) throws -> UUID {
            let shot = try #require(timeline.segments(sourceDuration: source).first)
            return shot.id
        }

        _ = try check("half speed", on: TimelineEdits(), [
            ((2, 3), (4, 6)), ((2, nil), (4, nil)), ((nil, 3), (nil, 6)), ((nil, nil), (nil, nil)),
        ]) { $0.setSpeed(segmentID: try firstShot($0), rate: half, sourceDuration: source) }

        // A title across the new freeze grows. One that ends where it starts doesn't.
        let frozen = try check("a freeze at 1 s", on: TimelineEdits(), [
            ((2, 3), (4, 5)), ((0.5, 2.5), (0.5, 4.5)), ((0, 1), (0, 1)),
        ]) {
            $0.insertFreezeFrame(at: CMTime(value: 1, timescale: 1), duration: CMTime(value: 2, timescale: 1),
                                 sourceDuration: source) != nil
        }
        // A title that ends during the freeze keeps its distance from the freeze's start.
        _ = try check("half speed before that freeze", on: frozen, [((0, 1), (0, 2)), ((1, 2), (2, 3))]) {
            $0.setSpeed(segmentID: try firstShot($0), rate: half, sourceDuration: source)
        }

        // The middle shot runs from 2 to 4 s.
        let shots = try threeShots().timeline
        _ = try check("the middle shot deleted", on: shots, [
            ((1.5, 3.5), (1.5, 2)), ((2.5, 5), (2, 3)), ((1, 5), (1, 3)), ((2.5, 3.5), nil),
        ]) { $0.delete(segmentID: $0.segments(sourceDuration: source)[1].id, sourceDuration: 6) }

        _ = try check("the first second trimmed", on: TimelineEdits(), [((0.2, 0.8), nil), ((3, 4), (2, 3))]) {
            guard let cut = $0.split(at: 1, sourceDuration: 6.0) else { return false }
            return $0.dropShotPart(.start, atCut: cut, sourceDuration: 6) != nil
        }
    }
}

/// Every click cuts, however quickly they come.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineCutQueueTests {
    private let file = URL(fileURLWithPath: "/tmp/queue.mov")
    private let source = CMTime(value: 6, timescale: 1)

    @Test func waitingCutsFollowTheirFootageAndAreMadeInOrder() throws {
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
}
