import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditHistoryTests {
    private let asset = URL(fileURLWithPath: "/clips/one.mov")
    private let other = URL(fileURLWithPath: "/clips/two.mov")
    private let moved = URL(fileURLWithPath: "/moved/one.mov")

    /// A history with the state of the files it changes, so each step replays on what the last one left.
    private struct Session {
        var history = EditHistory()
        var grades: [URL: Grade] = [:]
        var moments: [URL: ClipMoments] = [:]
        var marks: [URL: MediaMark] = [:]
        var notes: [URL: PostNotes] = [:]
        var names: [URL: String] = [:]

        @discardableResult
        mutating func record(_ change: EditHistoryChange, label: String, scope: EditScope, coalescingKey: String? = nil,
                             gesture: UInt64? = nil, at time: ContinuousClock.Instant = .now,
                             sourceLocation: SourceLocation = #_sourceLocation) -> UUID {
            let recorded = history.record([change], label: label, scope: scope, coalescingKey: coalescingKey,
                                          gesture: gesture, at: time)
            #expect(recorded, sourceLocation: sourceLocation)
            grades[change.media] = change.after
            if change.beforeMoments != change.afterMoments { moments[change.media] = change.afterMoments }
            return history.entries.last?.id ?? UUID()
        }

        mutating func replay(_ direction: EditDirection, scope: EditScope? = nil, through: UUID? = nil,
                             sourceLocation: SourceLocation = #_sourceLocation) throws -> EditHistoryApplication {
            let (grades, moments, marks, notes, names) = (grades, moments, marks, notes, names)
            let result = history.perform(
                direction, scope: scope, through: through, current: { grades[$0] ?? Grade() },
                currentMoments: { moments[$0] ?? ClipMoments() }, currentMark: { marks[$0] ?? .unmarked },
                currentNotes: { notes[$0] ?? PostNotes() }, currentName: { names[$0] })
            let step = try #require(result, sourceLocation: sourceLocation)
            self.grades.merge(step.grades) { $1 }
            self.moments.merge(step.moments) { $1 }
            self.marks.merge(step.marks) { $1 }
            self.notes.merge(step.notes) { $1 }
            self.names.merge(step.renames) { $1 }
            for relink in step.relinks { moveValues(from: relink.from, to: relink.to) }
            // The step the menus name must be the one the list offers first.
            for next in [EditDirection.undo, .redo] {
                #expect(history.availability(next).entry?.id == history.choices(next).first?.id, sourceLocation: sourceLocation)
            }
            return step
        }

        mutating func relink(from old: URL, to new: URL) {
            history.relink(from: old, to: new)
            moveValues(from: old, to: new)
        }

        private mutating func moveValues(from old: URL, to new: URL) {
            grades[new] = grades.removeValue(forKey: old)
            moments[new] = moments.removeValue(forKey: old)
            marks[new] = marks.removeValue(forKey: old)
            notes[new] = notes.removeValue(forKey: old)
            let movedNames = names.keys.compactMap { url in
                VirtualCopyKey.relinkedURL(for: url, from: old, to: new).map { (url, $0) }
            }
            for (source, target) in movedNames {
                names[target] = names.removeValue(forKey: source)
            }
        }
    }

    @Test func undoingOneTabOrOneStepLeavesEverythingElseUnchanged() throws {
        let kept = try makeMoments()
        let edited = try makeMoments(updating: kept, label: "Edited")
        var styled = Grade()
        styled.styleLayers = [.init(name: "Warm", styleKey: "warm", strength: 0.42)]
        var cropped = styled
        cropped.crop = .square
        var cut = cropped
        #expect(cut.timeline.split(at: 1, sourceDuration: 6) != nil)

        var session = Session()
        session.record(.init(media: asset, before: Grade(), after: styled), label: "Apply Warm", scope: .styles)
        let add = session.record(.init(media: asset, before: styled, after: styled, afterMoments: kept),
                                     label: "Add Moment", scope: .timeline)
        session.record(.init(media: asset, before: styled, after: cropped), label: "Crop", scope: .picture)
        let split = session.record(.init(media: asset, before: cropped, after: cut), label: "Split", scope: .timeline)
        let edit = session.record(.init(media: asset, before: cut, after: cut, beforeMoments: kept, afterMoments: edited),
                                      label: "Edit Moment", scope: .timeline)
        session.record(.init(media: other, before: Grade(), after: Grade(), afterMoments: kept),
                       label: "Other Moment", scope: .timeline)

        // One tab's Undo skips the later steps made on the others.
        let unstyled = try session.replay(.undo, scope: .styles)
        #expect(unstyled.grades[asset]?.styleLayers.isEmpty == true)
        #expect(unstyled.grades[asset]?.crop == .square)
        #expect(unstyled.grades[asset]?.timeline == cut.timeline)
        #expect(session.history.availability(.undo).entry?.label == "Other Moment")
        #expect(session.history.availability(.redo, scope: .styles).canApply)
        let restyled = try session.replay(.redo, scope: .styles)
        #expect(restyled.grades[asset]?.styleLayers == styled.styleLayers)
        #expect(restyled.grades[asset]?.crop == .square)

        // One step chosen from the list goes back alone, unless a later step on the same moment needs it.
        #expect(session.history.availability(.undo, scope: .timeline, target: add).reason?.contains("Edit Moment") == true)
        let cutUndo = try session.replay(.undo, scope: .timeline, through: split)
        #expect(cutUndo.moments.isEmpty)
        #expect(cutUndo.grades[asset]?.crop == .square)
        #expect(cutUndo.grades[asset]?.timeline.hasEdits == false)
        #expect(try session.replay(.undo, scope: .timeline, through: edit).moments == [asset: kept])
        let addUndo = try session.replay(.undo, scope: .timeline, through: add)
        #expect(addUndo.grades.isEmpty)
        #expect(addUndo.moments == [asset: ClipMoments()])
        #expect(session.history.choices(.undo).map(\.label) == ["Other Moment", "Crop", "Apply Warm"])
        #expect(session.history.choices(.redo, scope: .timeline).map(\.label) == ["Add Moment", "Edit Moment", "Split"])
        #expect(session.history.availability(.redo, scope: .timeline, target: edit).reason?.contains("Add Moment") == true)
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

        // Linked looks: a look changed on one changes on all in one step, and what each has of its own stays.
        let third = URL(fileURLWithPath: "/clips/three.mov"), files = [asset, other, third]
        let mask = StyleLayerDecision(name: "Sky", styleKey: "cool", mask: .brush)
        let timed = StyleLayerDecision(name: "Flash", styleKey: "cool", startTime: 1, endTime: 2)
        var lead = Grade(), own = Grade()
        lead.styleLayers = [.init(name: "Warm", styleKey: "warm")]
        own.styleLayers = [.init(name: "Cool", styleKey: "cool"), mask, timed]
        own.picture.exposure = 0.5
        own.shotMatch = ShotMatchLayer()
        var linked = Session()
        linked.grades = [asset: lead, other: own, third: own]
        func commit(_ changes: [EditHistoryChange], key: String? = nil) {
            var all = changes
            LinkedLooks.propagating(&all) { [grades = linked.grades] id in grades.filter { $0.value.lookLink == id } }
            let recorded = linked.history.record(all, label: "Look", scope: .styles, coalescingKey: key, gesture: key == nil ? nil : 7)
            #expect(recorded)
            for change in all { linked.grades[change.media] = change.after }
        }
        func strengths(_ urls: [URL]) -> [Double?] { urls.map { linked.grades[$0]?.styleLayers.first?.strength } }
        commit(LinkedLooks.linking(files) { [grades = linked.grades] in grades[$0] ?? Grade() })
        let joined = linked.grades
        #expect(LinkedLooks.groups(in: files) { joined[$0] ?? Grade() }.map(\.files) == [files])
        for value in [0.8, 0.6, 0.4] {
            let before = linked.grades[other] ?? Grade()
            var after = before
            after.styleLayers[0].strength = value
            commit([.init(media: other, before: before, after: after)], key: "strength")
        }
        #expect(strengths(files) == [0.4, 0.4, 0.4] && linked.history.entries.count == 2)
        for file in [other, third] {
            let grade = linked.grades[file]
            #expect(grade?.styleLayers.map(\.name) == ["Warm", "Sky", "Flash"])
            #expect(grade?.picture == own.picture && grade?.shotMatch == own.shotMatch)
        }
        #expect(try linked.replay(.undo).grades.count == 3)
        #expect(strengths(files) == [1, 1, 1])
        // One taken out keeps its look, and the others go on without it. Undo brings it back in.
        commit(LinkedLooks.unlinking([third]) { [grades = linked.grades] in grades[$0] ?? Grade() })
        let before = linked.grades[asset] ?? Grade()
        var after = before
        after.styleLayers = []
        commit([.init(media: asset, before: before, after: after)])
        #expect(linked.grades[third]?.styleLayers == joined[third]?.styleLayers)
        #expect(linked.grades[other]?.styleLayers == [mask, timed])
        _ = try linked.replay(.undo)
        _ = try linked.replay(.undo)
        #expect(files.allSatisfy { linked.grades[$0]?.lookLink == joined[asset]?.lookLink } && joined[asset]?.lookLink != nil)

        // Localising a shared layer detaches that file in the same step and spreads nothing.
        let groupID = try #require(linked.grades[asset]?.lookLink)
        let beforeMask = try #require(linked.grades[other])
        var afterMask = beforeMask
        afterMask.styleLayers[0].mask = .brush
        var maskBatch = [EditHistoryChange(media: other, before: beforeMask, after: afterMask)]
        let maskSpread = LinkedLooks.propagating(&maskBatch) { [grades = linked.grades] id in
            grades.filter { $0.value.lookLink == id }
        }
        #expect(maskSpread.isEmpty)
        #expect(maskBatch.count == 1 && maskBatch[0].after.lookLink == nil)
        let maskRecorded = linked.history.record(maskBatch, label: "Mask", scope: .styles)
        #expect(maskRecorded)
        linked.grades[other] = maskBatch[0].after
        #expect(linked.grades[other]?.lookLink == nil)
        #expect(linked.grades[asset]?.styleLayers.map(\.name) == ["Warm"])
        #expect(linked.grades[third]?.styleLayers.map(\.name) == ["Warm", "Sky", "Flash"])
        _ = try linked.replay(.undo)
        #expect(linked.grades[other]?.lookLink == groupID && linked.grades[other]?.styleLayers[0].mask == .whole)
        var afterTimed = beforeMask
        afterTimed.styleLayers[0].startTime = 0.5
        var timedBatch = [EditHistoryChange(media: other, before: beforeMask, after: afterTimed)]
        let timedSpread = LinkedLooks.propagating(&timedBatch) { [grades = linked.grades] id in
            grades.filter { $0.value.lookLink == id }
        }
        #expect(timedSpread.isEmpty && timedBatch[0].after.lookLink == nil)

        // Propagating rewrites an in-batch member whose own grade did not change (e.g. moments only).
        let moment = try makeMoments()
        let beforeLead = try #require(linked.grades[asset])
        var afterLead = beforeLead
        afterLead.styleLayers[0].strength = 0.5
        let beforeOther = try #require(linked.grades[other])
        var mixedBatch = [
            EditHistoryChange(media: asset, before: beforeLead, after: afterLead),
            EditHistoryChange(media: other, before: beforeOther, after: beforeOther, afterMoments: moment)
        ]
        let mixedExtra = LinkedLooks.propagating(&mixedBatch) { [grades = linked.grades] id in
            grades.filter { $0.value.lookLink == id }
        }
        #expect(mixedBatch[1].after.styleLayers.first?.strength == 0.5)
        #expect(mixedBatch[1].afterMoments == moment)
        #expect(mixedExtra.map(\.media) == [third])
        let mixedRecorded = linked.history.record(mixedBatch, label: "Mixed", scope: .batch)
        #expect(mixedRecorded)
        for change in mixedBatch {
            linked.grades[change.media] = change.after
            if change.beforeMoments != change.afterMoments { linked.moments[change.media] = change.afterMoments }
        }
        #expect(try linked.replay(.undo).grades.count == 3)
        #expect(linked.grades[other]?.styleLayers.first?.strength == 1)

        // Applying keeps each local layer after the same number of shared layers (or after the last one).
        var targetOrder = Grade()
        targetOrder.styleLayers = [
            StyleLayerDecision(name: "Top", styleKey: "cool", mask: .brush),
            StyleLayerDecision(name: "Old1", styleKey: "warm"),
            StyleLayerDecision(name: "Mid", styleKey: "cool", mask: .brush),
            StyleLayerDecision(name: "Old2", styleKey: "warm"),
            StyleLayerDecision(name: "Bot", styleKey: "cool", mask: .brush)
        ]
        var twoShared = Grade()
        twoShared.styleLayers = [
            StyleLayerDecision(name: "New1", styleKey: "warm"),
            StyleLayerDecision(name: "New2", styleKey: "cool")
        ]
        #expect(LinkedLooks.applying(from: twoShared, to: targetOrder).styleLayers.map(\.name) == ["Top", "New1", "Mid", "New2", "Bot"])
        var oneShared = Grade()
        oneShared.styleLayers = [StyleLayerDecision(name: "New1", styleKey: "warm")]
        #expect(LinkedLooks.applying(from: oneShared, to: targetOrder).styleLayers.map(\.name) == ["Top", "New1", "Mid", "Bot"])

        // A target local layer sharing an id with an incoming shared layer gets a fresh id.
        let collidingID = UUID()
        var incomingColliding = Grade()
        incomingColliding.styleLayers = [StyleLayerDecision(id: collidingID, name: "Shared", styleKey: "warm")]
        var targetColliding = Grade()
        targetColliding.styleLayers = [StyleLayerDecision(id: collidingID, name: "Masked", styleKey: "warm", mask: .brush)]
        let resolvedCollision = LinkedLooks.applying(from: incomingColliding, to: targetColliding)
        #expect(resolvedCollision.styleLayers.count == 2)
        #expect(Set(resolvedCollision.styleLayers.map(\.id)).count == 2)
        #expect(resolvedCollision.styleLayers.first(where: { $0.name == "Shared" })?.id == collidingID)
        #expect(resolvedCollision.styleLayers.first(where: { $0.name == "Masked" })?.id != collidingID)

        // Styles and lookLink changes on the same file conflict in both directions.
        var conflictSession = Session()
        var styledOnly = Grade()
        styledOnly.styleLayers = [StyleLayerDecision(name: "Warm", styleKey: "warm")]
        var styledAndLinked = styledOnly
        styledAndLinked.lookLink = groupID
        let styleFirst = conflictSession.record(.init(media: asset, before: Grade(), after: styledOnly),
                                                label: "Style", scope: .styles)
        let linkSecond = conflictSession.record(.init(media: asset, before: styledOnly, after: styledAndLinked),
                                                label: "Link Look", scope: .styles)
        #expect(!conflictSession.history.availability(.undo, scope: .styles, target: styleFirst).canApply)
        #expect(conflictSession.history.availability(.undo, scope: .styles, target: linkSecond).canApply)
        // A file that came back with an old look has lost its link since, and undo still works.
        conflictSession.grades[asset]?.lookLink = nil
        #expect(try conflictSession.replay(.undo).grades.count == 1)
        #expect(conflictSession.grades[asset]?.styleLayers == styledOnly.styleLayers)
        var reverseConflict = Session()
        var linkedOnly = Grade()
        linkedOnly.lookLink = groupID
        var linkedThenStyled = linkedOnly
        linkedThenStyled.styleLayers = [StyleLayerDecision(name: "Warm", styleKey: "warm")]
        let linkFirst = reverseConflict.record(.init(media: asset, before: Grade(), after: linkedOnly),
                                               label: "Link Look", scope: .styles)
        _ = reverseConflict.record(.init(media: asset, before: linkedOnly, after: linkedThenStyled),
                                   label: "Style", scope: .styles)
        #expect(!reverseConflict.history.availability(.undo, scope: .styles, target: linkFirst).canApply)

        // Returning files with stale shared looks lose their link; reloaded copies of the same style match.
        let lutURL = FileManager.default.temporaryDirectory.appending(path: "lutty-linked-\(UUID().uuidString).cube")
        defer { try? FileManager.default.removeItem(at: lutURL) }
        try """
        TITLE "Identity"
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """.write(to: lutURL, atomically: true, encoding: .utf8)
        let loadedLookA = try Cube(file: lutURL)
        let loadedLookB = try Cube(file: lutURL)
        #expect(loadedLookA.id != loadedLookB.id)
        var existingMember = Grade()
        existingMember.look = loadedLookA
        existingMember.lookLink = groupID
        var returningSame = Grade()
        returningSame.look = loadedLookB
        returningSame.lookLink = groupID
        var returningStale = Grade()
        returningStale.look = Cube(stock: .warm)
        returningStale.lookLink = groupID
        let staleReturning = LinkedLooks.staleReturningLinks(
            in: [other, third],
            grade: { $0 == other ? returningSame : returningStale },
            existingMembers: { $0 == groupID ? [asset: existingMember] : [:] }
        )
        #expect(staleReturning == [third])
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

    @Test func eachDragIsOneStepWhateverItsTiming() throws {
        var session = Session()
        let start = ContinuousClock.now
        func setExposure(_ value: Double, gesture: UInt64?, after milliseconds: Int) {
            let before = session.grades[asset] ?? Grade()
            var after = before
            after.picture.exposure = value
            session.record(.init(media: asset, before: before, after: after), label: "Adjust Style Controls",
                           scope: .styles, coalescingKey: "picture.exposure", gesture: gesture,
                           at: start.advanced(by: .milliseconds(milliseconds)))
        }
        // Two completed drags 100 ms apart are two entries, though the time rule alone would merge them.
        setExposure(0.1, gesture: 1, after: 0)
        setExposure(0.2, gesture: 1, after: 50)
        setExposure(0.4, gesture: 2, after: 150)
        // One held drag that pauses 700 ms between values stays one entry.
        setExposure(0.5, gesture: 3, after: 300)
        setExposure(0.9, gesture: 3, after: 1000)
        // Without a gesture, keys and other inputs merge while they are less than 650 ms apart.
        setExposure(1.1, gesture: nil, after: 1200)
        setExposure(1.2, gesture: nil, after: 1400)
        setExposure(1.3, gesture: nil, after: 2200)
        #expect(session.history.entries.count == 5)
        for expected in [1.2, 0.9, 0.4, 0.2, 0] {
            #expect(try session.replay(.undo).grades[asset]?.picture.exposure == expected)
        }
        for expected in [0.2, 0.4, 0.9, 1.2, 1.3] {
            #expect(try session.replay(.redo).grades[asset]?.picture.exposure == expected)
        }

        // A drag that begins to change a second kind of edit, as when a trim reaches a title, is still one step.
        let initial = Grade()
        var trimmed = initial
        #expect(trimmed.timeline.split(at: 1, sourceDuration: 4) != nil)
        var reached = trimmed
        #expect(reached.timeline.split(at: 2, sourceDuration: 4) != nil)
        reached.textOverlays = [TextOverlay(kind: .title)]
        var past = reached
        #expect(past.timeline.split(at: 3, sourceDuration: 4) != nil)
        var trim = Session()
        for (step, change) in [(initial, trimmed), (trimmed, reached), (reached, past)].enumerated() {
            trim.record(.init(media: asset, before: change.0, after: change.1), label: "Trim Shot", scope: .timeline,
                        coalescingKey: "trim", gesture: 1, at: start.advanced(by: .milliseconds(step * 40)))
        }
        #expect(trim.history.entries.count == 1)
        let undo = try trim.replay(.undo)
        #expect(undo.grades[asset]?.timeline == initial.timeline && undo.grades[asset]?.textOverlays.isEmpty == true)
        let redo = try trim.replay(.redo)
        #expect(redo.grades[asset]?.timeline == past.timeline && redo.grades[asset]?.textOverlays == past.textOverlays)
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
        var session = Session()
        let crop = session.record(.init(media: asset, before: Grade(), after: edited), label: "Square Crop", scope: .picture)
        session.history.record([
            .init(media: other, isAdded: false, position: 4), .init(media: asset, isAdded: false, position: 1),
        ], label: "Remove from Project")

        let undo = try session.replay(.undo)
        #expect(undo.membership == [
            .init(media: asset, isAdded: true, position: 1), .init(media: other, isAdded: true, position: 4),
        ])
        #expect(undo.grades.isEmpty && undo.marks.isEmpty)
        #expect(try session.replay(.redo).membership.map(\.isAdded) == [false, false])

        // Going back past both puts the file back and undoes its edit.
        let both = try session.replay(.undo, through: crop)
        #expect(both.grades[asset]?.crop == Grade().crop)
        #expect(both.membership.count == 2)

        // A file relinked while it is out of the project comes back at its new place.
        let removal = try #require(session.history.choices(.redo).last?.id)
        _ = try session.replay(.redo, through: removal)
        session.history.relink(from: asset, to: moved)
        #expect(try session.replay(.undo).membership == [
            .init(media: moved, isAdded: true, position: 1), .init(media: other, isAdded: true, position: 4),
        ])
    }

    @Test func aStepThatNoLongerMatchesAnyFileChangesNothing() throws {
        let kept = try makeMoments()
        var cut = Grade()
        #expect(cut.timeline.split(at: 1, sourceDuration: 6) != nil)
        let cutWithMoment = EditHistoryChange(media: asset, before: Grade(), after: cut, afterMoments: kept)
        #expect(cutWithMoment.inferredScope == .timeline)
        #expect(cutWithMoment.inferredLabel == "Edit Timeline")
        var history = EditHistory()
        history.record([cutWithMoment, .init(media: other, before: Grade(), after: Grade(), afterMoments: kept)],
                       label: "Batch", scope: .batch)
        let batch = try #require(history.entries.last?.id)
        var exposed = cut
        exposed.picture.exposure = 0.2
        history.record([.init(media: asset, before: cut, after: exposed)], label: "Exposure", scope: .styles)

        var uncut = exposed
        uncut.timeline = Grade().timeline

        func undoBoth(grade: Grade, moments: [URL: ClipMoments]) -> EditHistoryApplication? {
            history.perform(.undo, through: batch, current: { $0 == asset ? grade : nil }, currentMoments: { moments[$0] },
                            currentMark: { _ in nil })
        }
        let states: [(name: String, grade: Grade, moments: [URL: ClipMoments])] = [
            ("one file's moments can't be read", exposed, [asset: kept]),
            ("one file's moments have changed", exposed, [asset: kept, other: ClipMoments()]),
            ("the cut file's moments have changed", exposed, [asset: ClipMoments(), other: kept]),
            ("the cut has changed", uncut, [asset: kept, other: kept]),
        ]
        for state in states {
            let undo = undoBoth(grade: state.grade, moments: state.moments)
            #expect(undo == nil, "\(state.name)")
            #expect(history.choices(.undo).map(\.label) == ["Exposure", "Batch"], "\(state.name)")
        }

        let undone = undoBoth(grade: exposed, moments: [asset: kept, other: kept])
        let undo = try #require(undone)
        #expect(undo.entries.map(\.label) == ["Exposure", "Batch"])
        #expect(Set(undo.grades.keys) == [asset])
        #expect(undo.grades[asset]?.timeline == Grade().timeline)
        #expect(undo.grades[asset]?.picture == Grade().picture)
        #expect(undo.moments == [asset: ClipMoments(), other: ClipMoments()])

        let stale = history.perform(.redo, current: { undo.grades[$0] }, currentMoments: { _ in kept }, currentMark: { _ in nil })
        #expect(stale == nil)
        #expect(history.choices(.redo).map(\.label) == ["Batch", "Exposure"])
        let redone = history.perform(.redo, current: { undo.grades[$0] }, currentMoments: { undo.moments[$0] },
                                     currentMark: { _ in nil })
        let redo = try #require(redone)
        #expect(redo.grades[asset]?.timeline == cut.timeline)
        #expect(redo.moments == [asset: kept, other: kept])
    }

    @Test func everyKindOfStepReplaysAloneAndFollowsARelinkedFile() throws {
        let start = ContinuousClock.now, third = URL(fileURLWithPath: "/clips/three.mov")
        var exposed = Grade()
        exposed.picture.exposure = 0.75
        let kept = try makeMoments()
        let edited = try makeMoments(updating: kept, label: "Edited")
        // Notes of only spaces count as empty, but going back to them must still work.
        let blankNotes = PostNotes(caption: "   \n")

        var session = Session()
        let mark = session.history.record([.init(media: asset, before: MediaMark.unmarked, after: .pick)],
                                          label: "Mark Pick", scope: .media)
        #expect(mark)
        session.marks[asset] = .pick
        for (index, change) in [(PostNotes(), PostNotes(caption: "Hello")), (PostNotes(caption: "Hello"), blankNotes)].enumerated() {
            session.history.record([EditHistoryNoteChange(media: asset, before: change.0, after: change.1)],
                                   label: "Edit Post Notes", scope: .media, coalescingKey: "notes",
                                   at: start.advanced(by: .milliseconds(index * 100)))
            session.notes[asset] = change.1
        }
        session.record(.init(media: asset, before: Grade(), after: exposed), label: "Exposure", scope: .styles)
        for (index, change) in [(ClipMoments(), kept), (kept, edited)].enumerated() {
            let step = EditHistoryChange(media: asset, before: exposed, after: exposed,
                                         beforeMoments: change.0, afterMoments: change.1)
            #expect(step.inferredScope == .timeline)
            #expect(step.inferredLabel == "Edit Moments")
            session.record(step, label: "Set Moment", scope: .timeline, coalescingKey: "moment",
                           at: start.advanced(by: .milliseconds(index * 100)))
        }
        session.record(.init(media: asset, before: exposed, after: exposed, beforeMoments: edited), label: "Remove Moment",
                       scope: .timeline)
        // A held key moves the file twice, past one that only makes room.
        for (index, change) in [([], [other, asset, third]), ([other, asset, third], [other, third, asset])].enumerated() {
            session.history.record(EditHistoryOrderChange(media: [asset], before: change.0, after: change.1), label: "Move",
                                   coalescingKey: "order", at: start.advanced(by: .milliseconds(index * 100)))
        }
        // Typing and dragging each left one step.
        let labels = ["Mark Pick", "Edit Post Notes", "Exposure", "Set Moment", "Remove Moment", "Move"]
        #expect(session.history.entries.map(\.label) == labels)

        // An order from before a later one can't go back alone, whichever files the two moved.
        var orders = session.history
        orders.record(EditHistoryOrderChange(media: [other], before: [other, third, asset], after: [third, other, asset]), label: "Move")
        #expect(!orders.availability(.undo, scope: .media, target: orders.entries[5].id).canApply)

        // The mark goes back alone, past the later steps on the same file.
        let markStep = try #require(session.history.entries.first?.id)
        let unmarked = try session.replay(.undo, scope: .media, through: markStep)
        #expect(unmarked.grades.isEmpty && unmarked.notes.isEmpty)
        #expect(unmarked.marks == [asset: .unmarked])
        _ = try session.replay(.redo, scope: .media)

        // Each step takes back its own kind of edit and no other.
        let undone = try labels.map { _ in try session.replay(.undo) }
        #expect(undone.map(\.moments) == [[:], [asset: edited], [asset: ClipMoments()], [:], [:], [:]])
        #expect(undone.map(\.notes) == [[:], [:], [:], [:], [asset: PostNotes()], [:]])
        #expect(undone.map(\.marks) == [[:], [:], [:], [:], [:], [asset: .unmarked]])
        #expect(undone.map { $0.grades[asset]?.picture.exposure } == [nil, nil, nil, 0, nil, nil])
        #expect(undone.map(\.order) == [[], nil, nil, nil, nil, nil])

        session.relink(from: asset, to: moved)
        let redone = try labels.map { _ in try session.replay(.redo) }
        #expect(redone.map { $0.entries.map(\.label) } == labels.map { [$0] })
        #expect(redone.allSatisfy { $0.entries.first?.media == [moved] })
        #expect(redone.map(\.marks) == [[moved: .pick], [:], [:], [:], [:], [:]])
        #expect(redone.map(\.notes) == [[:], [moved: blankNotes], [:], [:], [:], [:]])
        #expect(redone.map(\.moments) == [[:], [:], [:], [moved: edited], [moved: ClipMoments()], [:]])
        #expect(redone.map(\.order) == [nil, nil, nil, nil, nil, [other, third, moved]])
        #expect(redone.map { Array($0.grades.keys) } == [[], [], [moved], [], [], []])
        #expect(redone[2].grades[moved]?.picture.exposure == 0.75)

        // Steps follow a relinked replacement file too, or they would no longer match the edit.
        let take = URL(fileURLWithPath: "/takes/one.mov"), movedTake = URL(fileURLWithPath: "/moved/take.mov")
        var spoken = Grade()
        spoken.audio.voiceReplacements = [VoiceReplacement(start: 0, end: 1, sourcePath: take.path)]
        var replaced = spoken
        replaced.pictureReplacements = [PictureReplacement(start: 0, end: 1, sourcePath: take.path)]
        session = Session()
        session.record(.init(media: other, before: Grade(), after: spoken), label: "Replace Voice", scope: .audio)
        session.record(.init(media: other, before: spoken, after: replaced), label: "Replace Screen", scope: .timeline)
        session.history.moveReferences(from: take, to: movedTake)
        session.grades[other] = replaced.movingReferences { $0 == take.path ? movedTake.path : nil }
        #expect(try session.replay(.undo).grades[other]?.pictureReplacements.isEmpty == true)
        #expect(try session.replay(.undo).grades[other]?.audio.voiceReplacements.isEmpty == true)

        // Relinking can be a step of its own. Undone, the steps before it belong to the missing file again.
        session = Session()
        session.record(.init(media: asset, before: Grade(), after: exposed), label: "Exposure", scope: .styles)
        session.relink(from: asset, to: moved)
        let recorded = session.history.record([EditHistoryRelinkChange(from: asset, to: moved)], label: "Relink File")
        #expect(recorded)
        let relinkStep = try #require(session.history.entries.last)
        #expect(relinkStep.media == [moved])
        #expect(session.history.valueDetail(for: relinkStep.id) == "clips → moved")
        let back = try session.replay(.undo)
        #expect(back.relinks == [EditHistoryRelinkChange(from: moved, to: asset)] && back.grades.isEmpty)
        #expect(session.history.entries.allSatisfy { $0.media == [asset] })
        #expect(try session.replay(.undo).grades[asset]?.picture.exposure == 0)
        // Both again in one go: the edit is under the missing file's name until the files move.
        let both = try session.replay(.redo, through: relinkStep.id)
        #expect(both.grades[asset]?.picture.exposure == 0.75)
        #expect(both.relinks == [EditHistoryRelinkChange(from: asset, to: moved)])
        #expect(session.history.entries.allSatisfy { $0.media == [moved] })
        // The missing file came back and was edited, so its edits and these can't both be under its name.
        session.record(.init(media: asset, before: Grade(), after: exposed), label: "Exposure", scope: .styles)
        let blocked = session.history.availability(.undo, scope: .media)
        #expect(blocked.entry?.id == relinkStep.id && blocked.reason?.contains(asset.lastPathComponent) == true)
        let refused = session.history.perform(.undo, scope: .media, current: { session.grades[$0] }, currentMark: { _ in nil })
        #expect(refused == nil)

        // Another file matched to the one that moved, and a snapshot of it, name the new place in every step.
        func matched(to file: URL) -> Grade {
            var grade = Grade()
            grade.shotMatch = ShotMatchLayer(reference: ShotMatchReference(path: file.path))
            return grade
        }
        let id = UUID()
        func list(_ file: URL) throws -> Data {
            try JSONEncoder().encode([file.path, VirtualCopyKey.path(copying: file.path, id: id), "/clips/one.move", "é"])
        }
        session = Session()
        session.record(.init(media: other, before: Grade(), after: matched(to: asset)), label: "Shot Match", scope: .styles)
        session.history.record([EditHistorySnapshotsChange(media: other, before: Data("[]".utf8), after: try list(asset))],
                               label: "Take Snapshot")
        session.relink(from: asset, to: moved)
        session.grades[other] = matched(to: moved)
        let movedSnapshots = try list(moved)
        let snapshotUndone = session.history.perform(.undo, current: { session.grades[$0] }, currentMark: { _ in nil },
                                                     currentSnapshots: { _ in movedSnapshots })
        #expect(snapshotUndone?.snapshots == [other: Data("[]".utf8)])
        #expect(try session.replay(.undo).grades[other]?.shotMatch == nil)
        #expect(try session.replay(.redo).grades[other]?.shotMatch?.reference.path == moved.path)

        // Deleted virtual copies and their history entries follow their file across relink, undo and redo.
        let copyID = UUID()
        let assetCopy = URL(fileURLWithPath: VirtualCopyKey.path(copying: asset.path, id: copyID))
        let movedCopy = URL(fileURLWithPath: VirtualCopyKey.path(copying: moved.path, id: copyID))
        session = Session()
        session.record(.init(media: assetCopy, before: Grade(), after: exposed), label: "Exposure", scope: .styles)
        session.history.record([EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)],
                               label: "Delete Virtual Copy")
        session.relink(from: asset, to: moved)
        let copyRelinked = session.history.record([EditHistoryRelinkChange(from: asset, to: moved)], label: "Relink File")
        #expect(copyRelinked)
        #expect(session.history.entries.map(\.media) == [[movedCopy], [movedCopy], [moved]])
        let copyBack = try session.replay(.undo)
        #expect(copyBack.relinks == [EditHistoryRelinkChange(from: moved, to: asset)])
        #expect(session.history.entries.map(\.media) == [[assetCopy], [assetCopy], [asset]])
        _ = try session.replay(.redo)
        #expect(session.history.entries.map(\.media) == [[movedCopy], [movedCopy], [moved]])
        // A copy added or edited on the missing file also blocks undoing the relink onto it.
        var copyBlocked = session
        copyBlocked.record(.init(media: assetCopy, before: Grade(), after: exposed), label: "Exposure", scope: .styles)
        #expect(!copyBlocked.history.availability(.undo, scope: .media).canApply)
        // Undoing Delete Virtual Copy after a relink puts the copy back under the relinked file's path.
        var afterRelink = Session()
        afterRelink.record(.init(media: assetCopy, before: Grade(), after: exposed), label: "Exposure", scope: .styles)
        afterRelink.history.record([EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)],
                                   label: "Delete Virtual Copy")
        afterRelink.relink(from: asset, to: moved)
        let restored = try afterRelink.replay(.undo)
        #expect(restored.membership == [EditHistoryMembershipChange(media: movedCopy, isAdded: true, position: 1)])

        // Renaming a virtual copy is one undo step, follows a relink, and undoes cleanly even after deletion.
        var renamed = Session()
        renamed.names[assetCopy] = "Mono"
        let renameRecorded = renamed.history.record(
            [EditHistoryRenameChange(media: assetCopy, before: "Warm", after: "Mono")],
            label: "Rename Virtual Copy"
        )
        #expect(renameRecorded)
        let renameEntry = try #require(renamed.history.entries.last)
        #expect(renamed.history.valueDetail(for: renameEntry.id) == "Warm → Mono")
        let renameUndone = try renamed.replay(.undo)
        #expect(renameUndone.renames == [assetCopy: "Warm"] && renamed.names[assetCopy] == "Warm")
        let renameRedone = try renamed.replay(.redo)
        #expect(renameRedone.renames == [assetCopy: "Mono"] && renamed.names[assetCopy] == "Mono")

        // Deleting a renamed copy and jumping Undo through the rename restores both the copy and its original name.
        let deleteRecorded = renamed.history.record(
            [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)],
            label: "Delete Virtual Copy"
        )
        #expect(deleteRecorded)
        let jumpBack = try renamed.replay(.undo, through: renameEntry.id)
        #expect(jumpBack.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: true, position: 1)])
        #expect(jumpBack.renames == [assetCopy: "Warm"] && renamed.names[assetCopy] == "Warm")
        let deleteEntry = try #require(renamed.history.entries.last)
        let jumpForward = try renamed.replay(.redo, through: deleteEntry.id)
        #expect(jumpForward.renames == [assetCopy: "Mono"] && renamed.names[assetCopy] == "Mono")
        #expect(jumpForward.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)])

        // Undoing a rename after a relink renames the copy at its relinked path, and undoing both moves it back.
        var relinkedRename = Session()
        relinkedRename.names[assetCopy] = "Mono"
        let relinkedRenameRecorded = relinkedRename.history.record(
            [EditHistoryRenameChange(media: assetCopy, before: "Warm", after: "Mono")],
            label: "Rename Virtual Copy"
        )
        #expect(relinkedRenameRecorded)
        let relinkedRenameEntry = try #require(relinkedRename.history.entries.last)
        relinkedRename.relink(from: asset, to: moved)
        let relinkStepRecorded = relinkedRename.history.record(
            [EditHistoryRelinkChange(from: asset, to: moved)],
            label: "Relink File"
        )
        #expect(relinkStepRecorded)
        #expect(relinkedRename.history.entries.map(\.media) == [[movedCopy], [moved]])
        let undoRenameAfterRelink = try relinkedRename.replay(.undo, scope: .media, through: relinkedRenameEntry.id)
        #expect(undoRenameAfterRelink.renames == [movedCopy: "Warm"] && relinkedRename.names[movedCopy] == "Warm")
        let redoRenameAfterRelink = try relinkedRename.replay(.redo, scope: .media, through: relinkedRenameEntry.id)
        #expect(redoRenameAfterRelink.renames == [movedCopy: "Mono"] && relinkedRename.names[movedCopy] == "Mono")
        let undoBothRelinkAndRename = try relinkedRename.replay(.undo, through: relinkedRenameEntry.id)
        #expect(undoBothRelinkAndRename.renames == [movedCopy: "Warm"])
        #expect(undoBothRelinkAndRename.relinks == [EditHistoryRelinkChange(from: moved, to: asset)])
        #expect(relinkedRename.names[assetCopy] == "Warm")
        #expect(relinkedRename.history.entries.map(\.media) == [[assetCopy], [asset]])

        // A later copy added on the same file blocks selective undo of an earlier rename so names can't collide.
        var peerConflict = Session()
        let otherCopy = URL(fileURLWithPath: VirtualCopyKey.path(copying: asset.path, id: UUID()))
        peerConflict.names[assetCopy] = "Mono"
        let firstRenameRecorded = peerConflict.history.record(
            [EditHistoryRenameChange(media: assetCopy, before: "Warm", after: "Mono")],
            label: "Rename Virtual Copy"
        )
        #expect(firstRenameRecorded)
        let firstRenameID = try #require(peerConflict.history.entries.last?.id)
        let secondCopyRecorded = peerConflict.history.record(
            [EditHistoryMembershipChange(media: otherCopy, isAdded: true, position: 2)],
            label: "Create Virtual Copy"
        )
        #expect(secondCopyRecorded)
        #expect(!peerConflict.history.availability(.undo, scope: .media, target: firstRenameID).canApply)

        // An earlier delete followed by another copy's rename blocks selective undo of the delete, while a global jump undoes both.
        var deleteThenRename = Session()
        deleteThenRename.names[otherCopy] = "Warm"
        let earlierDeleteRecorded = deleteThenRename.history.record(
            [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)],
            label: "Delete Virtual Copy"
        )
        #expect(earlierDeleteRecorded)
        let earlierDeleteID = try #require(deleteThenRename.history.entries.last?.id)
        let peerRenameRecorded = deleteThenRename.history.record(
            [EditHistoryRenameChange(media: otherCopy, before: "Cool", after: "Warm")],
            label: "Rename Virtual Copy"
        )
        #expect(peerRenameRecorded)
        let peerRenameID = try #require(deleteThenRename.history.entries.last?.id)
        #expect(!deleteThenRename.history.availability(.undo, scope: .media, target: earlierDeleteID).canApply)
        let deleteAndRenameUndone = try deleteThenRename.replay(.undo, through: earlierDeleteID)
        #expect(deleteAndRenameUndone.renames == [otherCopy: "Cool"] && deleteThenRename.names[otherCopy] == "Cool")
        #expect(deleteAndRenameUndone.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: true, position: 1)])
        let deleteAndRenameRedone = try deleteThenRename.replay(.redo, through: peerRenameID)
        #expect(deleteAndRenameRedone.renames == [otherCopy: "Warm"] && deleteThenRename.names[otherCopy] == "Warm")
        #expect(deleteAndRenameRedone.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)])

        // Create, rename and delete undone in one jump leaves the copy deleted with its original name ready for Redo.
        var lifecycle = Session()
        lifecycle.names[assetCopy] = "Mono"
        let createRecorded = lifecycle.history.record(
            [EditHistoryMembershipChange(media: assetCopy, isAdded: true, position: 1)],
            label: "Create Virtual Copy"
        )
        #expect(createRecorded)
        let createID = try #require(lifecycle.history.entries.last?.id)
        let lifecycleRenameRecorded = lifecycle.history.record(
            [EditHistoryRenameChange(media: assetCopy, before: "Warm", after: "Mono")],
            label: "Rename Virtual Copy"
        )
        #expect(lifecycleRenameRecorded)
        let lifecycleDeleteRecorded = lifecycle.history.record(
            [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)],
            label: "Delete Virtual Copy"
        )
        #expect(lifecycleDeleteRecorded)
        let allUndone = try lifecycle.replay(.undo, through: createID)
        #expect(allUndone.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)])
        #expect(allUndone.renames == [assetCopy: "Warm"] && lifecycle.names[assetCopy] == "Warm")
        let recreateStep = try lifecycle.replay(.redo)
        #expect(recreateStep.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: true, position: 1)])
        #expect(recreateStep.renames.isEmpty)
        let reRenameStep = try lifecycle.replay(.redo)
        #expect(reRenameStep.renames == [assetCopy: "Mono"] && lifecycle.names[assetCopy] == "Mono")
        let reDeleteStep = try lifecycle.replay(.redo)
        #expect(reDeleteStep.membership == [EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1)])

        // Create, rename and remove original undone in one jump deletes the copy; jump Redo keeps it saved with its original.
        var removedWithOriginal = Session()
        removedWithOriginal.names[assetCopy] = "Mono"
        let createdBeforeRemove = removedWithOriginal.history.record(
            [EditHistoryMembershipChange(media: assetCopy, isAdded: true, position: 1)],
            label: "Create Virtual Copy"
        )
        #expect(createdBeforeRemove)
        let createdBeforeRemoveID = try #require(removedWithOriginal.history.entries.last?.id)
        let renamedBeforeRemove = removedWithOriginal.history.record(
            [EditHistoryRenameChange(media: assetCopy, before: "Warm", after: "Mono")],
            label: "Rename Virtual Copy"
        )
        #expect(renamedBeforeRemove)
        let removedOriginal = removedWithOriginal.history.record(
            [
                EditHistoryMembershipChange(media: asset, isAdded: false, position: 0),
                EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1),
            ],
            label: "Remove from Project"
        )
        #expect(removedOriginal)
        let removedOriginalID = try #require(removedWithOriginal.history.entries.last?.id)
        let jumpPastCreate = try removedWithOriginal.replay(.undo, through: createdBeforeRemoveID)
        #expect(jumpPastCreate.renames == [assetCopy: "Warm"] && removedWithOriginal.names[assetCopy] == "Warm")
        #expect(jumpPastCreate.membership == [
            EditHistoryMembershipChange(media: asset, isAdded: true, position: 0),
            EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1, keepsSavedCopy: false),
        ])
        let jumpRedoToRemoved = try removedWithOriginal.replay(.redo, through: removedOriginalID)
        #expect(jumpRedoToRemoved.renames == [assetCopy: "Mono"] && removedWithOriginal.names[assetCopy] == "Mono")
        #expect(jumpRedoToRemoved.membership == [
            EditHistoryMembershipChange(media: asset, isAdded: false, position: 0),
            EditHistoryMembershipChange(media: assetCopy, isAdded: false, position: 1, keepsSavedCopy: true),
        ])
    }

    @Test func marksUndoAndRedoWithTheirTable() throws {
        let third = moved, unmarked = URL(fileURLWithPath: "/clips/four.mov")
        var table = MediaMarkTable()
        var session = Session()
        func apply(_ marks: [URL: MediaMark], label: String) -> [URL: MediaMark] {
            let previous = table.applyMarks(marks)
            session.history.record(previous.map { EditHistoryMarkChange(media: $0.key, before: $0.value, after: marks[$0.key] ?? .unmarked) },
                                   label: label, scope: .media)
            return previous
        }
        #expect(apply([asset: .pick], label: "Mark Pick") == [asset: .unmarked])
        // Only files whose mark changes are part of the step.
        let bulk: [URL: MediaMark] = [asset: .reject, other: .pick, third: .reject, unmarked: .unmarked]
        #expect(apply(bulk, label: "Auto-Pick Best in Groups") == [asset: .pick, other: .unmarked, third: .unmarked])
        #expect(table.applyMarks(bulk).isEmpty)
        #expect(session.history.entries.count == 2)

        func replay(_ direction: EditDirection) throws -> [URL: MediaMark] {
            session.marks = [asset, other, third].reduce(into: [:]) { $0[$1] = table.mark(for: $1) }
            let marks = try session.replay(direction).marks
            table.applyMarks(marks)
            return marks
        }
        #expect(try replay(.undo) == [asset: .pick, other: .unmarked, third: .unmarked])
        #expect(try replay(.undo) == [asset: .unmarked])
        #expect(table.isEmpty)
        #expect(try replay(.redo) == [asset: .pick])
        #expect(try replay(.redo) == [asset: .reject, other: .pick, third: .reject])

        // Relinking to a file with its own mark is refused, so neither mark is lost.
        let collided = table.relink(from: asset, to: other)
        #expect(!collided)
        #expect(table.mark(for: asset) == .reject && table.mark(for: other) == .pick)
        let relinked = table.relink(from: asset, to: unmarked)
        #expect(relinked)
        #expect(table.mark(for: asset) == .unmarked && table.mark(for: unmarked) == .reject)
    }

    @Test func marksAndEditsAreCappedSeparately() throws {
        var exposures = [Grade()]
        for value in [0.1, 0.2, 0.3] {
            var next = Grade()
            next.picture.exposure = value
            exposures.append(next)
        }
        func markFiles(_ count: Int, in history: inout EditHistory) {
            for index in 0..<count {
                history.record([.init(media: URL(fileURLWithPath: "/shoot/\(index).jpg"), before: MediaMark.unmarked, after: .pick)],
                               label: "Mark \(index)", scope: .media)
            }
        }
        // Marking more files than the edit history holds must not push out an edit.
        var session = Session()
        session.record(.init(media: asset, before: exposures[0], after: exposures[1]), label: "Exposure", scope: .styles)
        markFiles(150, in: &session.history)
        #expect(session.history.entries.count == 151)
        #expect(try session.replay(.undo, scope: .styles).grades[asset]?.picture == exposures[0].picture)

        var bounded = Session(history: EditHistory(limit: 2, markLimit: 3))
        bounded.record(.init(media: asset, before: exposures[0], after: exposures[1]), label: "Edit 1", scope: .styles)
        markFiles(5, in: &bounded.history)
        bounded.record(.init(media: asset, before: exposures[1], after: exposures[2]), label: "Edit 2", scope: .styles)
        #expect(bounded.history.entries.map(\.label) == ["Edit 1", "Mark 2", "Mark 3", "Mark 4", "Edit 2"])
        bounded.record(.init(media: asset, before: exposures[2], after: exposures[3]), label: "Edit 3", scope: .styles)
        #expect(bounded.history.entries.map(\.label) == ["Mark 2", "Mark 3", "Mark 4", "Edit 2", "Edit 3"])
    }

    @Test func undoKeepsStylesWhoseFilesAreMissing() throws {
        var original = Grade()
        original.unresolvedCreativeStyle = "/styles/creative.cube"
        original.unresolvedTechnicalStyle = "/styles/input.cube"
        var adjusted = original
        adjusted.picture.exposure = 0.5
        var cleared = adjusted
        cleared.look = nil
        cleared.technicalLook = nil
        var session = Session()
        session.record(.init(media: asset, before: original, after: adjusted), label: "Exposure", scope: .styles)
        session.record(.init(media: asset, before: adjusted, after: cleared), label: "Clear Styles", scope: .styles)

        let undone = try #require(try session.replay(.undo).grades[asset])
        #expect(undone.unresolvedCreativeStyle == original.unresolvedCreativeStyle)
        #expect(undone.unresolvedTechnicalStyle == original.unresolvedTechnicalStyle)
        #expect(undone.picture.exposure == 0.5)
        let redone = try #require(try session.replay(.redo).grades[asset])
        #expect(redone.unresolvedCreativeStyle == nil && redone.unresolvedTechnicalStyle == nil)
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
