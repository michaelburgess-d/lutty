import CoreMedia
import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditHistoryTests {
    private let asset = URL(fileURLWithPath: "/clips/one.mov")
    private let other = URL(fileURLWithPath: "/clips/two.mov")

    @Test func tabUndoLeavesLaterIndependentFieldsUnchanged() throws {
        let initial = Grade()
        var styled = initial
        styled.styleLayers = [.init(name: "Warm", styleKey: "warm", strength: 0.42)]
        var cropped = styled
        cropped.crop = .square
        var history = EditHistory()
        let appliedStyle = history.record([.init(media: asset, before: initial, after: styled)], label: "Apply Warm", scope: .styles)
        let appliedCrop = history.record([.init(media: asset, before: styled, after: cropped)], label: "Square Crop", scope: .picture)
        #expect(appliedStyle)
        #expect(appliedCrop)

        let undo = try #require(history.perform(.undo, scope: .styles, current: { _ in cropped }) { _ in .unmarked })
        let unstyled = try #require(undo.grades[asset])
        #expect(unstyled.styleLayers.isEmpty)
        #expect(unstyled.crop == .square)
        #expect(history.availability(.undo).entry?.label == "Square Crop")
        #expect(history.availability(.redo, scope: .styles).canApply)

        let redo = try #require(history.perform(.redo, scope: .styles, current: { _ in unstyled }) { _ in .unmarked })
        #expect(redo.grades[asset]?.styleLayers == styled.styleLayers)
        #expect(redo.grades[asset]?.crop == .square)
    }

    @Test func timelineAndTimedTextAreHistoryDependenciesInBothDirections() throws {
        var history = EditHistory()
        let initial = Grade()
        var cut = initial
        #expect(cut.timeline.split(at: 1, sourceDuration: 4) != nil)
        var titled = cut
        var title = TextOverlay(kind: .title)
        title.start = 0.5
        title.end = 2
        titled.textOverlays = [title]

        history.record([.init(media: asset, before: initial, after: cut)], label: "Split", scope: .timeline)
        history.record([.init(media: asset, before: cut, after: titled)], label: "Title", scope: .text)
        #expect(history.availability(.undo, scope: .timeline).reason?.contains("Title") == true)
        #expect(history.perform(.undo, scope: .timeline, current: { _ in titled }, currentMark: { _ in .unmarked }) == nil)

        let removeTitle = try #require(history.perform(.undo, current: { _ in titled }) { _ in .unmarked })
        let removeCut = try #require(history.perform(.undo, current: { removeTitle.grades[$0] }) { _ in .unmarked })
        #expect(removeCut.grades[asset]?.timeline.hasEdits == false)
        #expect(history.availability(.redo, scope: .text).reason?.contains("Split") == true)

        let redoID = try #require(history.choices(.redo).last?.id)
        let restored = try #require(history.perform(.redo, through: redoID, current: { removeCut.grades[$0] }) { _ in .unmarked })
        #expect(restored.entries.map(\.label) == ["Split", "Title"])
        #expect(restored.grades[asset]?.textOverlays == [title])
        #expect(restored.grades[asset]?.timeline.segments(sourceDuration: 4).count == 2)
    }

    @Test func compoundChangesAreAtomicAndNewEditsClearRedo() throws {
        let initial = Grade()
        var batch = initial
        batch.crop = .square
        batch.styleLayers = [.init(name: "Warm", styleKey: "warm")]
        var history = EditHistory()
        history.record([
            .init(media: asset, before: initial, after: batch),
            .init(media: other, before: initial, after: batch)
        ], label: "Apply Recipe", scope: .batch)
        #expect(history.perform(.undo, current: { $0 == asset ? batch : initial }, currentMark: { _ in .unmarked }) == nil)
        #expect(history.entries.last?.isApplied == true)

        let restored = try #require(history.perform(.undo, current: { _ in batch }) { _ in .unmarked })
        #expect(restored.grades.count == 2)
        #expect(restored.grades[other]?.crop == .original)
        #expect(restored.grades[asset]?.styleLayers.isEmpty == true)

        var adjusted = initial
        adjusted.picture.warmth = 0.35
        history.record([.init(media: asset, before: initial, after: adjusted)], label: "Warmth", scope: .picture)
        #expect(history.entries.map(\.label) == ["Warmth"])
        #expect(history.choices(.redo).isEmpty)
    }

    @Test func coalescingPreservesOriginalValueAndBoundsTheJournal() throws {
        var history = EditHistory(limit: 2)
        let initial = Grade()
        var first = initial
        first.picture.exposure = 0.2
        var last = first
        last.picture.exposure = 0.7
        let start = ContinuousClock.now

        history.record([.init(media: asset, before: initial, after: first)], label: "Exposure", scope: .picture,
                       coalescingKey: "exposure", at: start)
        history.record([.init(media: asset, before: first, after: last)], label: "Exposure", scope: .picture,
                       coalescingKey: "exposure", at: start.advanced(by: .milliseconds(180)))
        #expect(history.entries.count == 1)
        let undo = try #require(history.perform(.undo, current: { _ in last }) { _ in .unmarked })
        #expect(undo.grades[asset]?.picture == initial.picture)
        let redo = try #require(history.perform(.redo, current: { undo.grades[$0] }) { _ in .unmarked })
        #expect(redo.grades[asset]?.picture == last.picture)

        var cropped = last
        cropped.crop = .square
        var titled = cropped
        titled.textOverlays = [TextOverlay(kind: .title)]
        history.record([.init(media: asset, before: last, after: cropped)], label: "Crop", scope: .picture)
        history.record([.init(media: asset, before: cropped, after: titled)], label: "Title", scope: .text)
        #expect(history.entries.map(\.label) == ["Crop", "Title"])
    }

    @Test func aDragThatReachesATitleIsStillOneStep() throws {
        let initial = Grade()
        var trimmed = initial
        #expect(trimmed.timeline.split(at: 1, sourceDuration: 4) != nil)
        var reached = trimmed
        #expect(reached.timeline.split(at: 2, sourceDuration: 4) != nil)
        reached.textOverlays = [TextOverlay(kind: .title)]
        var past = reached
        #expect(past.timeline.split(at: 3, sourceDuration: 4) != nil)

        var history = EditHistory()
        let start = ContinuousClock.now
        for (step, change) in [(initial, trimmed), (trimmed, reached), (reached, past)].enumerated() {
            history.record([.init(media: asset, before: change.0, after: change.1)], label: "Trim Shot", scope: .timeline,
                           coalescingKey: "trim", gesture: 1, at: start.advanced(by: .milliseconds(step * 40)))
        }
        #expect(history.entries.count == 1)
        let undo = try #require(history.perform(.undo, current: { _ in past }) { _ in .unmarked })
        #expect(undo.grades[asset]?.timeline == initial.timeline && undo.grades[asset]?.textOverlays.isEmpty == true)
        let redo = try #require(history.perform(.redo, current: { undo.grades[$0] }) { _ in .unmarked })
        #expect(redo.grades[asset]?.timeline == past.timeline && redo.grades[asset]?.textOverlays == past.textOverlays)
    }

    @Test func aCutWaitsForLaterKeyframesAndCoversItMoves() throws {
        let initial = Grade()
        var cut = initial
        #expect(cut.timeline.split(at: 1, sourceDuration: 4) != nil)
        /// Whether the cut can't be undone before `change`.
        func holdsBackTheCut(_ change: (inout Grade) -> Void) -> Bool {
            var next = cut
            change(&next)
            var history = EditHistory()
            history.record([.init(media: asset, before: initial, after: cut)], label: "Split", scope: .timeline)
            history.record([.init(media: asset, before: cut, after: next)], label: "Later", scope: .text)
            return !history.availability(.undo, scope: .timeline).canApply
        }
        // Keyframes move even when the effect has no start or end of its own.
        #expect(holdsBackTheCut {
            $0.videoFX = [VideoFXSpan(kind: .zoomPulse, intensityTrack: KeyframedTrack(keyframes: [Keyframe(time: 2, value: 1)]))]
        })
        #expect(!holdsBackTheCut { $0.videoFX = [VideoFXSpan(kind: .zoomPulse)] })
        #expect(holdsBackTheCut { $0.reelCover = ReelCover(timeSeconds: 2) })
        #expect(!holdsBackTheCut { $0.reelCover = ReelCover(timeSeconds: 2, sourceTimeSeconds: 2) })
    }

    @Test func sliderGesturesBoundUndoEntriesWhateverTheirTiming() throws {
        var history = EditHistory()
        var grade = Grade()
        let start = ContinuousClock.now
        func drag(to value: Double, gesture: UInt64?, after milliseconds: Int) {
            var next = grade
            next.picture.exposure = value
            history.record([.init(media: asset, before: grade, after: next)], label: "Adjust Style Controls",
                           scope: .styles, coalescingKey: "picture.exposure", gesture: gesture,
                           at: start.advanced(by: .milliseconds(milliseconds)))
            grade = next
        }
        // Two completed drags 100 ms apart are two entries, though the time rule alone would merge them.
        drag(to: 0.1, gesture: 1, after: 0)
        drag(to: 0.2, gesture: 1, after: 50)
        drag(to: 0.4, gesture: 2, after: 150)
        // One held drag that pauses 700 ms between values stays one entry.
        drag(to: 0.5, gesture: 3, after: 300)
        drag(to: 0.9, gesture: 3, after: 1000)
        #expect(history.entries.count == 3)

        var restored: [Double] = []
        var current = grade
        for _ in 0..<3 {
            let undo = try #require(history.perform(.undo, current: { _ in current }) { _ in .unmarked })
            current = try #require(undo.grades[asset])
            restored.append(current.picture.exposure)
        }
        #expect(restored == [0.4, 0.2, 0])

        // Without a gesture, keys and other inputs keep the 650 ms rule.
        var keys = EditHistory()
        var keyed = Grade()
        for (index, milliseconds) in [0, 200, 1000].enumerated() {
            var next = keyed
            next.picture.exposure = Double(index + 1) / 10
            keys.record([.init(media: asset, before: keyed, after: next)], label: "Adjust Style Controls",
                        scope: .styles, coalescingKey: "picture.exposure", at: start.advanced(by: .milliseconds(milliseconds)))
            keyed = next
        }
        #expect(keys.entries.count == 2)
    }

    @Test func replayPreservesRuntimeStylesAndRipplePreference() throws {
        var history = EditHistory()
        let base = Grade()
        var preference = base
        preference.timeline.rippleDelete = false
        preference.layerStyles["imported"] = Cube(stock: .warm)
        let transient = EditHistoryChange(media: asset, before: base, after: preference)
        #expect(transient.inferredScope == nil)
        let recorded = history.record([transient], label: "Transient", scope: .timeline)
        #expect(!recorded)

        var cut = preference
        #expect(cut.timeline.split(at: 1.5, sourceDuration: 5) != nil)
        history.record([.init(media: asset, before: preference, after: cut)], label: "Split", scope: .timeline)
        #expect(history.entries.count == 1)

        cut.layerStyles["imported"] = Cube(stock: .cool)
        cut.timeline.rippleDelete = true
        let undo = try #require(history.perform(.undo, current: { _ in cut }) { _ in .unmarked })
        #expect(undo.grades[asset]?.timeline.hasEdits == false)
        #expect(undo.grades[asset]?.timeline.rippleDelete == true)
        #expect(undo.grades[asset]?.layerStyles["imported"]?.title == "Cool")
    }

    @Test func removingFilesUndoesAndRedoesWithoutTouchingTheirEdits() throws {
        var edited = Grade()
        edited.crop = .square
        var history = EditHistory()
        history.record([.init(media: asset, before: Grade(), after: edited)], label: "Square Crop", scope: .picture)
        history.record([
            .init(media: other, isAdded: false, position: 4), .init(media: asset, isAdded: false, position: 1),
        ], label: "Remove from Project")

        let undo = try #require(history.perform(.undo, current: { _ in edited }) { _ in .unmarked })
        #expect(undo.membership == [
            .init(media: asset, isAdded: true, position: 1), .init(media: other, isAdded: true, position: 4),
        ])
        #expect(undo.grades.isEmpty && undo.marks.isEmpty)
        let redo = try #require(history.perform(.redo, current: { _ in edited }) { _ in .unmarked })
        #expect(redo.membership.map(\.isAdded) == [false, false])

        // Going back past both puts the file back and undoes its edit.
        let first = try #require(history.entries.first?.id)
        let both = try #require(history.perform(.undo, through: first, current: { _ in edited }) { _ in .unmarked })
        #expect(both.grades[asset]?.crop == Grade().crop)
        #expect(both.membership.count == 2)
    }

    @Test func aRelinkedFileCanStillBePutBack() throws {
        var history = EditHistory()
        history.record([.init(media: asset, isAdded: false, position: 0)], label: "Remove from Project")
        history.relink(from: asset, to: other)
        let undo = try #require(history.perform(.undo, current: { _ in nil }) { _ in nil })
        #expect(undo.membership == [.init(media: other, isAdded: true, position: 0)])
    }

    @Test func momentEditsUndoAndRedoThroughTheSameHistory() throws {
        let grade = Grade()
        let empty = ClipMoments()
        let kept = try makeMoments()
        let original = try #require(kept.moments.first)
        var adjusted = try original.adjusted(start: CMTime(value: 1, timescale: 1), end: CMTime(value: 4, timescale: 1),
                                             timeline: grade.timeline, sourceDuration: CMTime(value: 6, timescale: 1))
        adjusted.label = "Edited"
        var edited = kept
        try edited.upsert(adjusted)
        adjusted.state = .dismissed
        var dismissed = edited
        try dismissed.upsert(adjusted)
        var removed = dismissed
        removed.remove(id: original.id)
        #expect(removed == empty)

        var history = EditHistory()
        let states = [empty, kept, edited, dismissed, removed]
        let labels = ["Add Moment", "Edit Moment", "Dismiss Moment", "Remove Moment"]
        for index in labels.indices {
            let change = EditHistoryChange(media: asset, before: grade, after: grade,
                                           beforeMoments: states[index], afterMoments: states[index + 1])
            #expect(change.inferredScope == .timeline)
            #expect(change.inferredLabel == "Edit Moments")
            let recorded = history.record([change], label: labels[index], scope: .timeline)
            #expect(recorded)
        }
        #expect(history.choices(.undo, scope: .timeline).map(\.label) == Array(labels.reversed()))

        var current = removed
        for index in labels.indices.reversed() {
            let undoResult = history.perform(.undo, scope: .timeline, current: { _ in nil },
                                             currentMoments: { _ in current }, currentMark: { _ in .unmarked })
            let undo = try #require(undoResult)
            #expect(undo.entries.map(\.label) == [labels[index]])
            #expect(undo.grades.isEmpty)
            #expect(undo.moments == [asset: states[index]])
            current = try #require(undo.moments[asset])
        }
        #expect(history.choices(.redo).map(\.label) == labels)
        for index in labels.indices {
            let redoResult = history.perform(.redo, current: { _ in nil }, currentMoments: { _ in current },
                                             currentMark: { _ in .unmarked })
            let redo = try #require(redoResult)
            #expect(redo.entries.map(\.label) == [labels[index]])
            #expect(redo.grades.isEmpty)
            #expect(redo.moments == [asset: states[index + 1]])
            current = try #require(redo.moments[asset])
        }

        let first = try #require(history.entries.first?.id)
        let undoAllResult = history.perform(.undo, through: first, current: { _ in nil },
                                            currentMoments: { _ in current }, currentMark: { _ in .unmarked })
        let undoAll = try #require(undoAllResult)
        #expect(undoAll.entries.map(\.label) == Array(labels.reversed()))
        #expect(undoAll.moments == [asset: empty])
    }

    @Test func missingOrStaleMomentsRejectAMixedBatchAndTheEntireHistorySelection() throws {
        let base = Grade()
        var cropped = base
        cropped.crop = .square
        let empty = ClipMoments()
        let kept = try makeMoments()
        var history = EditHistory()
        history.record([
            .init(media: asset, before: base, after: cropped),
            .init(media: other, before: base, after: base, afterMoments: kept)
        ], label: "Batch", scope: .batch)
        let batch = try #require(history.entries.last?.id)
        var styled = cropped
        styled.picture.exposure = 0.2
        history.record([.init(media: asset, before: cropped, after: styled)], label: "Exposure", scope: .styles)

        #expect(history.perform(.undo, through: batch, current: { _ in styled }, currentMark: { _ in .unmarked }) == nil)
        #expect(history.perform(.undo, through: batch, current: { _ in styled },
                                currentMoments: { _ in empty }, currentMark: { _ in .unmarked }) == nil)
        #expect(history.choices(.redo).isEmpty)
        #expect(history.choices(.undo).map(\.label) == ["Exposure", "Batch"])

        let undoResult = history.perform(.undo, through: batch, current: { $0 == asset ? styled : nil },
                                         currentMoments: { $0 == other ? kept : nil }, currentMark: { _ in .unmarked })
        let undo = try #require(undoResult)
        #expect(undo.entries.map(\.label) == ["Exposure", "Batch"])
        #expect(Set(undo.grades.keys) == [asset])
        #expect(undo.grades[asset]?.crop == base.crop)
        #expect(undo.grades[asset]?.picture == base.picture)
        #expect(undo.moments == [other: empty])
        #expect(history.perform(.redo, current: { undo.grades[$0] }, currentMoments: { _ in kept },
                                currentMark: { _ in .unmarked }) == nil)
        #expect(history.choices(.redo).map(\.label) == ["Batch", "Exposure"])
    }

    @Test func combinedCutAndMomentEditReplaysAtomically() throws {
        let initial = Grade()
        var cut = initial
        #expect(cut.timeline.split(at: 1, sourceDuration: 6) != nil)
        let empty = ClipMoments()
        let kept = try makeMoments()
        let change = EditHistoryChange(media: asset, before: initial, after: cut, afterMoments: kept)
        #expect(change.inferredScope == .timeline)
        #expect(change.inferredLabel == "Edit Timeline")

        var history = EditHistory()
        history.record([change], label: "Cut and Add Moment", scope: .timeline)
        #expect(history.perform(.undo, current: { _ in initial }, currentMoments: { _ in kept }, currentMark: { _ in .unmarked }) == nil)
        #expect(history.perform(.undo, current: { _ in cut }, currentMoments: { _ in empty }, currentMark: { _ in .unmarked }) == nil)
        #expect(history.entries.last?.isApplied == true)

        let undoResult = history.perform(.undo, current: { _ in cut }, currentMoments: { _ in kept }, currentMark: { _ in .unmarked })
        let undo = try #require(undoResult)
        #expect(undo.grades[asset]?.timeline == initial.timeline)
        #expect(undo.moments == [asset: empty])
        let redoResult = history.perform(.redo, current: { undo.grades[$0] }, currentMoments: { undo.moments[$0] }, currentMark: { _ in .unmarked })
        let redo = try #require(redoResult)
        #expect(redo.grades[asset]?.timeline == cut.timeline)
        #expect(redo.moments == [asset: kept])
    }

    @Test func selectiveMomentHistoryKeepsCutsAndOtherClipsIndependent() throws {
        let initial = Grade()
        let empty = ClipMoments()
        let kept = try makeMoments()
        let edited = try makeMoments(updating: kept, label: "Edited")
        var history = EditHistory()
        history.record([.init(media: asset, before: initial, after: initial, afterMoments: kept)],
                       label: "Add Moment", scope: .timeline)
        let add = try #require(history.entries.last?.id)
        var cropped = initial
        cropped.crop = .square
        history.record([.init(media: asset, before: initial, after: cropped)], label: "Crop", scope: .picture)
        var cut = cropped
        #expect(cut.timeline.split(at: 1, sourceDuration: 6) != nil)
        history.record([.init(media: asset, before: cropped, after: cut)], label: "Split", scope: .timeline)
        let split = try #require(history.entries.last?.id)
        history.record([.init(media: asset, before: cut, after: cut, beforeMoments: kept, afterMoments: edited)],
                       label: "Edit Moment", scope: .timeline)
        let edit = try #require(history.entries.last?.id)
        history.record([.init(media: other, before: initial, after: initial, afterMoments: kept)],
                       label: "Other Moment", scope: .timeline)

        #expect(history.availability(.undo, scope: .timeline, target: add).reason?.contains("Edit Moment") == true)
        let cutUndo = try #require(history.perform(.undo, scope: .timeline, through: split, current: { _ in cut }) { _ in .unmarked })
        #expect(cutUndo.moments.isEmpty)
        #expect(cutUndo.grades[asset]?.crop == .square)
        #expect(cutUndo.grades[asset]?.timeline.hasEdits == false)
        let editUndoResult = history.perform(.undo, scope: .timeline, through: edit,
                                             current: { cutUndo.grades[$0] }, currentMoments: { _ in edited },
                                             currentMark: { _ in .unmarked })
        let editUndo = try #require(editUndoResult)
        #expect(editUndo.moments == [asset: kept])
        let addUndoResult = history.perform(.undo, scope: .timeline, through: add,
                                            current: { cutUndo.grades[$0] }, currentMoments: { editUndo.moments[$0] },
                                            currentMark: { _ in .unmarked })
        let addUndo = try #require(addUndoResult)
        #expect(addUndo.grades.isEmpty)
        #expect(addUndo.moments == [asset: empty])
        #expect(history.choices(.undo).map(\.label) == ["Other Moment", "Crop"])
        #expect(history.choices(.redo, scope: .timeline).map(\.label) == ["Add Moment", "Edit Moment", "Split"])
        #expect(history.availability(.redo, scope: .timeline, target: edit).reason?.contains("Add Moment") == true)
    }

    @Test func coalescedMomentEditsReplayAtTheRelinkedURL() throws {
        let grade = Grade()
        let empty = ClipMoments()
        let kept = try makeMoments()
        let edited = try makeMoments(updating: kept, label: "Edited")
        let start = ContinuousClock.now
        var history = EditHistory()
        history.record([.init(media: asset, before: grade, after: grade, afterMoments: kept)],
                       label: "Set Moment", scope: .timeline, coalescingKey: "moment", at: start)
        history.record([.init(media: asset, before: grade, after: grade, beforeMoments: kept, afterMoments: edited)],
                       label: "Set Moment", scope: .timeline, coalescingKey: "moment",
                       at: start.advanced(by: .milliseconds(100)))
        #expect(history.entries.count == 1)
        history.relink(from: asset, to: other)
        #expect(history.entries.last?.media == [other])
        let undoResult = history.perform(.undo, current: { _ in nil }, currentMoments: { $0 == other ? edited : nil },
                                         currentMark: { _ in .unmarked })
        let undo = try #require(undoResult)
        #expect(undo.moments == [other: empty])
        let redoResult = history.perform(.redo, current: { _ in nil }, currentMoments: { undo.moments[$0] },
                                         currentMark: { _ in .unmarked })
        let redo = try #require(redoResult)
        #expect(redo.moments == [other: edited])
    }

    @Test func theNextStepIsTheFirstChoice() {
        let files = (0..<4).map { URL(fileURLWithPath: "/clips/\($0).mov") }
        let scopes: [EditScope] = [.media, .styles, .picture]
        var marks: [URL: MediaMark] = [:]
        var history = EditHistory(markLimit: 6)
        func check() {
            for direction in [EditDirection.undo, .redo] {
                #expect(history.availability(direction).entry?.id == history.choices(direction).first?.id)
            }
        }
        func step(_ direction: EditDirection, scope: EditScope?) {
            let current = marks
            let result = history.perform(direction, scope: scope, current: { _ in nil },
                                         currentMark: { current[$0] ?? .unmarked })
            #expect(result != nil)
            marks.merge(result?.marks ?? [:]) { $1 }
            check()
        }
        check()
        for (index, file) in (files + files).enumerated() {
            let before = marks[file] ?? .unmarked
            let after: MediaMark = before == .pick ? .reject : .pick
            history.record([EditHistoryMarkChange(media: file, before: before, after: after)],
                           label: "Mark \(index)", scope: scopes[index % 3])
            marks[file] = after
            check()
        }
        step(.undo, scope: nil)
        step(.undo, scope: .styles)
        step(.undo, scope: .media)
        #expect(history.choices(.redo).count == 3)
        step(.redo, scope: nil)
        step(.redo, scope: nil)
        step(.undo, scope: nil)
    }

    @Test func mergingKeepsTheSameEntries() {
        var history = EditHistory()
        var grade = Grade()
        func drag(to value: Double, gesture: UInt64) {
            var next = grade
            next.picture.exposure = value
            history.record([.init(media: asset, before: grade, after: next)], label: "Exposure", scope: .picture,
                           coalescingKey: "exposure", gesture: gesture)
            grade = next
        }
        let empty = history
        drag(to: 0.1, gesture: 1)
        #expect(!history.hasSameEntries(as: empty))
        let started = history
        drag(to: 0.2, gesture: 1)
        #expect(history.hasSameEntries(as: started))
        drag(to: 0.3, gesture: 2)
        #expect(!history.hasSameEntries(as: started))
        // Dragging back to where the gesture began removes its entry.
        let second = history
        drag(to: 0.2, gesture: 2)
        #expect(!history.hasSameEntries(as: second))
    }

    private func makeMoments() throws -> ClipMoments {
        let moment = try Moment.manual(at: CMTime(value: 2, timescale: 1), timeline: TimelineEdits(),
                                       sourceDuration: CMTime(value: 6, timescale: 1))
        var result = ClipMoments()
        try result.upsert(moment)
        return result
    }

    private func makeMoments(updating moments: ClipMoments, label: String) throws -> ClipMoments {
        var moment = try #require(moments.moments.first)
        moment.label = label
        var result = moments
        try result.upsert(moment)
        return result
    }
}
