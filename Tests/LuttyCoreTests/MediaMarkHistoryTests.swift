import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaMarkHistoryTests {
    private let first = URL(fileURLWithPath: "/shoot/IMG_0001.ARW")
    private let second = URL(fileURLWithPath: "/shoot/IMG_0002.ARW")
    private let third = URL(fileURLWithPath: "/shoot/IMG_0003.ARW")

    // MARK: - One-Time Legacy Migration & Relink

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

    @Test func markEntriesHaveSeparateCapAndDoNotEvictGradeHistory() throws {
        var history = EditHistory()
        let base = Grade()
        var graded = base
        graded.picture.exposure = 0.4
        let recordedGrade = history.record([.init(media: first, before: base, after: graded)], label: "Exposure", scope: .styles)
        #expect(recordedGrade)

        // Record 150 distinct mark entries (above the 100-entry grade cap).
        for index in 0..<150 {
            let item = URL(fileURLWithPath: "/shoot/cull_\(index).jpg")
            let recorded = history.record(
                [.init(media: item, before: .unmarked, after: .pick)],
                label: "Mark Pick",
                scope: .media
            )
            #expect(recorded)
        }

        // The earlier grade edit must survive all 150 mark entries.
        #expect(history.entries.count == 151)
        #expect(history.entries.first?.label == "Exposure")
        let gradeUndoResult = history.perform(
            .undo,
            scope: .styles,
            current: { _ in graded },
            currentMark: { _ in .unmarked }
        )
        let gradeUndo = try #require(gradeUndoResult)
        #expect(gradeUndo.grades[first]?.picture == base.picture)

        // Mark-only entries evict oldest mark-only entries once over their own cap, leaving non-mark entries intact.
        var bounded = EditHistory(limit: 2, markLimit: 3)
        var g1 = base
        g1.picture.exposure = 0.1
        var g2 = g1
        g2.picture.exposure = 0.2
        let recordedG1 = bounded.record([.init(media: first, before: base, after: g1)], label: "Grade 1", scope: .styles)
        #expect(recordedG1)
        for index in 0..<5 {
            let item = URL(fileURLWithPath: "/shoot/m_\(index).jpg")
            let recordedMark = bounded.record([.init(media: item, before: .unmarked, after: .reject)],
                                              label: "Mark \(index)", scope: .media)
            #expect(recordedMark)
        }
        let recordedG2 = bounded.record([.init(media: first, before: g1, after: g2)], label: "Grade 2", scope: .styles)
        #expect(recordedG2)

        #expect(bounded.entries.map(\.label) == ["Grade 1", "Mark 2", "Mark 3", "Mark 4", "Grade 2"])
    }
}
