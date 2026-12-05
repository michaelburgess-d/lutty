import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaMarkHistoryTests {
    private let first = URL(fileURLWithPath: "/shoot/IMG_0001.ARW")
    private let second = URL(fileURLWithPath: "/shoot/IMG_0002.ARW")
    private let third = URL(fileURLWithPath: "/shoot/IMG_0003.ARW")

    // MARK: - Snapshot Wire Compatibility

    @Test func snapshotMarksRoundTripAndDecodeLegacySnapshotWithoutField() throws {
        struct LegacySnapshot: Codable {
            var recentFolders: [String] = ["/shoot"]
            var page: String? = "Media"
        }
        struct ModernSnapshot: Codable, Equatable {
            var recentFolders: [String] = ["/shoot"]
            var page: String? = "Media"
            var marks: [String: MediaMark]? = nil
        }

        // Legacy library snapshot without `marks` decodes cleanly with `nil`.
        let legacyData = try JSONEncoder().encode(LegacySnapshot())
        let decodedLegacy = try JSONDecoder().decode(ModernSnapshot.self, from: legacyData)
        #expect(decodedLegacy.marks == nil)
        #expect(MediaMarkTable(decodedLegacy.marks).isEmpty)

        // Modern snapshot with marks round-trips losslessly.
        var table = MediaMarkTable()
        table.applyMarks([first: .pick, second: .reject])
        let modern = ModernSnapshot(marks: table.persistedMarks)
        let encodedModern = try JSONEncoder().encode(modern)
        let decodedModern = try JSONDecoder().decode(ModernSnapshot.self, from: encodedModern)
        #expect(decodedModern == modern)
        let restored = MediaMarkTable(decodedModern.marks)
        #expect(restored.mark(for: first) == .pick)
        #expect(restored.mark(for: second) == .reject)
        #expect(restored.mark(for: third) == .unmarked)

        // Empty marks normalize to nil so cleared libraries omit the optional field.
        table.applyMarks([first: .unmarked, second: .unmarked])
        #expect(table.persistedMarks == nil)
    }

    // MARK: - One-Time Legacy Migration & Relink

    @Test func oneTimeMigrationCopiesLegacyMarksWithoutLossAndNeverResurrectsClearedMarks() {
        let legacy: [String: MediaMark] = [
            "/shoot/./IMG_0001.ARW": .pick,
            second.path: .reject,
            third.path: .unmarked,
        ]
        let pending = [
            MediaMarkTable.PendingRelink(source: second.path, destination: "/shoot/renamed.ARW", mark: .reject)
        ]

        // First upgrade: library has no `marks` field yet; legacy marks and pending relinks migrate cleanly.
        let migrated = MediaMarkTable.loadAndMigrate(
            libraryMarks: nil,
            legacyMarks: legacy,
            legacyAlreadyMigrated: false,
            pendingRelinks: pending
        )
        #expect(migrated.libraryChanged)
        #expect(migrated.shouldClearLegacyStore)
        #expect(migrated.table.count == 2)
        #expect(migrated.table.mark(for: first) == .pick)
        #expect(migrated.table.mark(for: second) == .unmarked)
        #expect(migrated.table.mark(for: URL(fileURLWithPath: "/shoot/renamed.ARW")) == .reject)
        #expect(migrated.table.mark(for: third) == .unmarked)

        // Subsequent launch where library already holds marks: library is authoritative even if legacy wasn't cleared yet.
        let libraryAuthoritative = MediaMarkTable.loadAndMigrate(
            libraryMarks: [first.path: .reject],
            legacyMarks: [first.path: .pick, third.path: .pick],
            legacyAlreadyMigrated: false
        )
        #expect(!libraryAuthoritative.libraryChanged)
        #expect(libraryAuthoritative.shouldClearLegacyStore)
        #expect(libraryAuthoritative.table.mark(for: first) == .reject)
        #expect(libraryAuthoritative.table.mark(for: third) == .unmarked)

        // After migration completed and the user clears every mark, a restart with `libraryMarks == nil` stays empty.
        let clearedAfterMigration = MediaMarkTable.loadAndMigrate(
            libraryMarks: nil,
            legacyMarks: [:],
            legacyAlreadyMigrated: true
        )
        #expect(clearedAfterMigration.table.isEmpty)
        #expect(!clearedAfterMigration.libraryChanged)
        #expect(!clearedAfterMigration.shouldClearLegacyStore)
    }

    @Test func markRelinkMovesMarksAndRejectsCollisions() {
        var table = MediaMarkTable([first.path: .pick, second.path: .reject])
        // Collision with already-marked destination is refused without losing either mark.
        let collided = table.relink(from: first, to: second)
        #expect(!collided)
        #expect(table.mark(for: first) == .pick)
        #expect(table.mark(for: second) == .reject)

        // Moving to an unmarked destination transfers the mark cleanly.
        let moved = table.relink(from: first, to: third)
        #expect(moved)
        #expect(table.mark(for: first) == .unmarked)
        #expect(table.mark(for: third) == .pick)
    }

    // MARK: - Bulk applyMarks

    @Test func applyMarksReturnsExactPreviousValuesAndSupportsRoundTripRestore() {
        var table = MediaMarkTable([first.path: .pick])

        // Applying an identical mark returns empty and changes nothing.
        let noop = table.applyMarks([first: .pick, second: .unmarked])
        #expect(noop.isEmpty)
        #expect(table.mark(for: first) == .pick)

        // Bulk update returns exact previous marks (including `.unmarked`) for every changed URL.
        let previous = table.applyMarks([
            first: .reject,
            second: .pick,
            third: .unmarked,
        ])
        #expect(previous == [first: .pick, second: .unmarked])
        #expect(table.mark(for: first) == .reject)
        #expect(table.mark(for: second) == .pick)
        #expect(table.mark(for: third) == .unmarked)

        // Passing `previous` back restores the exact earlier state.
        let undone = table.applyMarks(previous)
        #expect(undone == [first: .reject, second: .pick])
        #expect(table.mark(for: first) == .pick)
        #expect(table.mark(for: second) == .unmarked)
    }

    // MARK: - EditHistory Mark Undo, Redo & Coalescing

    @Test func singleAndBulkMarksUndoAndRedoThroughEditHistory() throws {
        var table = MediaMarkTable()
        var history = EditHistory()
        let t0 = ContinuousClock.now

        // Single mark on `first`: unmarked -> pick.
        let singlePrev = table.applyMarks([first: .pick])
        let recordedSingle = history.record(
            [.init(media: first, before: singlePrev[first] ?? .unmarked, after: .pick)],
            label: MediaMarkTable.historyLabel(for: .pick),
            scope: .media,
            coalescingKey: MediaMarkTable.coalescingKey(for: first),
            at: t0
        )
        #expect(recordedSingle)

        // Bulk mark across three items as one atomic step.
        let bulkTarget: [URL: MediaMark] = [first: .reject, second: .pick, third: .reject]
        let bulkPrev = table.applyMarks(bulkTarget)
        let bulkChanges = [first, second, third].compactMap { url -> EditHistoryMarkChange? in
            guard let before = bulkPrev[url], let after = bulkTarget[url] else { return nil }
            return EditHistoryMarkChange(media: url, before: before, after: after)
        }
        let recordedBulk = history.record(bulkChanges, label: "Auto-Pick Best in Groups", scope: .media,
                                          at: t0.advanced(by: .milliseconds(100)))
        #expect(recordedBulk)
        #expect(history.entries.count == 2)

        // Undo bulk step restores exact previous marks (including `.unmarked` on `second` and `third`).
        let undoBulkResult = history.perform(
            .undo,
            current: { _ in nil },
            currentMoments: { _ in nil },
            currentMark: { table.mark(for: $0) }
        )
        let undoBulk = try #require(undoBulkResult)
        #expect(undoBulk.entries.map(\.label) == ["Auto-Pick Best in Groups"])
        #expect(undoBulk.marks == [first: .pick, second: .unmarked, third: .unmarked])
        table.applyMarks(undoBulk.marks)
        #expect(table.mark(for: first) == .pick)
        #expect(table.mark(for: second) == .unmarked)
        #expect(table.mark(for: third) == .unmarked)

        // Undo single step restores `first` to `.unmarked`.
        let undoSingleResult = history.perform(
            .undo,
            current: { _ in nil },
            currentMoments: { _ in nil },
            currentMark: { table.mark(for: $0) }
        )
        let undoSingle = try #require(undoSingleResult)
        #expect(undoSingle.marks == [first: .unmarked])
        table.applyMarks(undoSingle.marks)
        #expect(table.isEmpty)

        // Redo both steps in order restores the exact bulk result.
        let redoSingleResult = history.perform(
            .redo,
            current: { _ in nil },
            currentMoments: { _ in nil },
            currentMark: { table.mark(for: $0) }
        )
        let redoSingle = try #require(redoSingleResult)
        table.applyMarks(redoSingle.marks)
        #expect(table.mark(for: first) == .pick)

        let redoBulkResult = history.perform(
            .redo,
            current: { _ in nil },
            currentMoments: { _ in nil },
            currentMark: { table.mark(for: $0) }
        )
        let redoBulk = try #require(redoBulkResult)
        table.applyMarks(redoBulk.marks)
        #expect(table.mark(for: first) == .reject)
        #expect(table.mark(for: second) == .pick)
        #expect(table.mark(for: third) == .reject)
    }

    @Test func sameItemMarksWithin650msCoalesceWhileDifferentItemsAndSlowerEditsStaySeparate() throws {
        var history = EditHistory()
        let start = ContinuousClock.now
        let keyA = MediaMarkTable.coalescingKey(for: first)
        let keyB = MediaMarkTable.coalescingKey(for: second)

        // Rapid P -> X on `first` within 650 ms coalesces into one step (unmarked -> reject) with updated label.
        let step1 = history.record([.init(media: first, before: .unmarked, after: .pick)],
                                   label: "Mark Pick", scope: .media, coalescingKey: keyA, at: start)
        let step2 = history.record([.init(media: first, before: .pick, after: .reject)],
                                   label: "Mark Reject", scope: .media, coalescingKey: keyA,
                                   at: start.advanced(by: .milliseconds(250)))
        #expect(step1)
        #expect(step2)
        #expect(history.entries.count == 1)
        #expect(history.entries.first?.label == "Mark Reject")

        // Marking a DIFFERENT item 100 ms later is a separate step.
        let step3 = history.record([.init(media: second, before: .unmarked, after: .pick)],
                                   label: "Mark Pick", scope: .media, coalescingKey: keyB,
                                   at: start.advanced(by: .milliseconds(350)))
        #expect(step3)
        #expect(history.entries.count == 2)

        // Marking `second` again after > 650 ms is also a separate step.
        let step4 = history.record([.init(media: second, before: .pick, after: .reject)],
                                   label: "Mark Reject", scope: .media, coalescingKey: keyB,
                                   at: start.advanced(by: .milliseconds(1100)))
        #expect(step4)
        #expect(history.entries.count == 3)

        // Undoing the latest step restores `second` to `.pick`, leaving `first` untouched.
        var marks: [URL: MediaMark] = [first: .reject, second: .reject]
        let undo3Result = history.perform(.undo, current: { _ in nil }, currentMoments: { _ in nil },
                                          currentMark: { marks[$0] ?? .unmarked })
        let undo3 = try #require(undo3Result)
        #expect(undo3.marks == [second: .pick])
        marks.merge(undo3.marks) { _, new in new }

        let undo2Result = history.perform(.undo, current: { _ in nil }, currentMoments: { _ in nil },
                                          currentMark: { marks[$0] ?? .unmarked })
        let undo2 = try #require(undo2Result)
        #expect(undo2.marks == [second: .unmarked])
        marks.merge(undo2.marks) { _, new in new }

        // Undoing the coalesced step restores `first` all the way to `.unmarked` in one step.
        let undo1Result = history.perform(.undo, current: { _ in nil }, currentMoments: { _ in nil },
                                          currentMark: { marks[$0] ?? .unmarked })
        let undo1 = try #require(undo1Result)
        #expect(undo1.marks == [first: .unmarked])

        // Rapid P -> U back to the starting mark within 650 ms collapses the no-op entry away.
        var cancelHistory = EditHistory()
        let cancel1 = cancelHistory.record([.init(media: first, before: .unmarked, after: .pick)],
                                           label: "Mark Pick", scope: .media, coalescingKey: keyA, at: start)
        let cancel2 = cancelHistory.record([.init(media: first, before: .pick, after: .unmarked)],
                                           label: "Clear Mark", scope: .media, coalescingKey: keyA,
                                           at: start.advanced(by: .milliseconds(200)))
        #expect(cancel1)
        #expect(cancel2)
        #expect(cancelHistory.entries.isEmpty)
    }

    @Test func markHistoryInteroperatesWithGradesAndSurvivesRelink() throws {
        var history = EditHistory()
        let base = Grade()
        var graded = base
        graded.picture.exposure = 0.5

        let recordedMark = history.record([.init(media: first, before: .unmarked, after: .pick)],
                                          label: "Mark Pick", scope: .media)
        let recordedGrade = history.record([.init(media: first, before: base, after: graded)],
                                           label: "Exposure", scope: .styles)
        #expect(recordedMark)
        #expect(recordedGrade)

        // Selective `.media` undo works without being blocked by the later unrelated `.styles` edit.
        let undoMarkResult = history.perform(.undo, scope: .media,
                                             current: { _ in graded },
                                             currentMoments: { _ in nil },
                                             currentMark: { $0 == first ? .pick : .unmarked })
        let undoMark = try #require(undoMarkResult)
        #expect(undoMark.grades.isEmpty)
        #expect(undoMark.marks == [first: .unmarked])

        // Relinking `first` -> `third` retargets redo mark history to `third`.
        history.relink(from: first, to: third)
        let redoMarkResult = history.perform(.redo, scope: .media,
                                             current: { _ in graded },
                                             currentMoments: { _ in nil },
                                             currentMark: { $0 == third ? .unmarked : .reject })
        let redoMark = try #require(redoMarkResult)
        #expect(redoMark.entries.first?.media == [third])
        #expect(redoMark.marks == [third: .pick])
    }

    // MARK: - Default Mark Shortcuts & Profile Migration

    @Test func markShortcutsDefaultToPXUOutsideTextEntryAndYieldToUserOverrides() throws {
        let profile = ShortcutProfile()
        #expect(profile.validationProblems().isEmpty)
        #expect(ShortcutAction.markPick.defaults == [ShortcutChord("p")])
        #expect(ShortcutAction.markReject.defaults == [ShortcutChord("x")])
        #expect(ShortcutAction.clearMark.defaults == [ShortcutChord("u")])

        for action in [ShortcutAction.markPick, .markReject, .clearMark] {
            #expect(action.group == .media)
            #expect(action.scope == .asset)
            #expect(!action.worksWhileTyping)
            #expect(!action.repeats)
            for chord in action.defaults {
                #expect(chord.isValid && !chord.isReserved)
                #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
                #expect(profile.matching(chord, in: [.media, .asset]) == action)
            }
        }

        // User override on another overlapping action using P/X/U wins on decode, as does a direct override.
        var custom = ShortcutProfile()
        custom.set(ShortcutChord("p"), for: .resetPicture)
        custom.set(ShortcutChord("x"), for: .quickExport)
        custom.set(ShortcutChord("y"), for: .clearMark)
        let decoded = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(custom))
        #expect(decoded.validationProblems().isEmpty)
        #expect(decoded.bindings(for: .resetPicture) == [ShortcutChord("p")])
        #expect(decoded.bindings(for: .quickExport) == [ShortcutChord("x")])
        #expect(decoded.bindings(for: .markPick).isEmpty)
        #expect(decoded.bindings(for: .markReject).isEmpty)
        #expect(decoded.bindings(for: .clearMark) == [ShortcutChord("y")])
    }
}
