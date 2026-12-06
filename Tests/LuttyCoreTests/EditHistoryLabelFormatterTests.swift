import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

/// The one Undo/Redo label convention (`EditHistoryLabelFormatter`) and the History row's
/// second-line value detail (`EditHistory.valueDetail`), plan 65 UX-009.
///
/// Formatter entries are built directly through `@testable` access to the memberwise
/// initialiser, because a step recorded through `EditHistory.record` always names at least
/// one file; the direct form is the only way to cover the no-file wording. `valueDetail`
/// entries come from a real journal, as the History popover reads them.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditHistoryLabelFormatterTests {
    private let asset = URL(fileURLWithPath: "/clips/Lavender-Rec709.mov")
    private let other = URL(fileURLWithPath: "/clips/Sony-a7IV.ARW")
    private let third = URL(fileURLWithPath: "/clips/Warm.ARW")

    private func entry(label: String, scope: EditScope, media: [URL]) -> EditHistoryEntry {
        EditHistoryEntry(id: UUID(), sequence: 1, scope: scope, label: label, media: media, isApplied: true)
    }

    // MARK: - EditHistoryLabelFormatter

    @Test func singleFileTitlesNameTheFile() {
        let crop = entry(label: "Change Crop", scope: .picture, media: [asset])

        #expect(EditHistoryLabelFormatter.targetSummary(for: crop) == "Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.actionTitle(for: crop) == "Change Crop · Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.title(for: .undo, entry: crop) == "Undo Change Crop · Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.title(for: .redo, entry: crop) == "Redo Change Crop · Lavender-Rec709.mov")
        #expect(
            EditHistoryLabelFormatter.nextHeader(for: .undo, entry: crop)
                == "Next Undo: Change Crop · Lavender-Rec709.mov (Picture)"
        )
        #expect(
            EditHistoryLabelFormatter.nextHeader(for: .redo, entry: crop)
                == "Next Redo: Change Crop · Lavender-Rec709.mov (Picture)"
        )
        #expect(EditHistoryLabelFormatter.lastCommandReadout(for: crop) == "Change Crop · Lavender-Rec709.mov")
    }

    @Test func severalFilesSummariseAsACount() {
        let twoFiles = entry(label: "Mark Pick", scope: .media, media: [asset, other])
        let threeFiles = entry(label: "Mark Pick", scope: .media, media: [asset, other, third])

        #expect(EditHistoryLabelFormatter.targetSummary(for: twoFiles) == "2 files")
        #expect(EditHistoryLabelFormatter.targetSummary(for: threeFiles) == "3 files")
        #expect(EditHistoryLabelFormatter.actionTitle(for: threeFiles) == "Mark Pick · 3 files")
        #expect(EditHistoryLabelFormatter.title(for: .undo, entry: threeFiles) == "Undo Mark Pick · 3 files")
        #expect(
            EditHistoryLabelFormatter.nextHeader(for: .undo, entry: threeFiles)
                == "Next Undo: Mark Pick · 3 files (Media)"
        )
    }

    @Test func entryWithoutFilesUsesItsLabelAlone() {
        let reset = entry(label: "Reset Edits", scope: .styles, media: [])

        #expect(EditHistoryLabelFormatter.targetSummary(for: reset).isEmpty)
        #expect(EditHistoryLabelFormatter.actionTitle(for: reset) == "Reset Edits")
        #expect(EditHistoryLabelFormatter.title(for: .undo, entry: reset) == "Undo Reset Edits")
        #expect(EditHistoryLabelFormatter.title(for: .redo, entry: reset) == "Redo Reset Edits")
        #expect(
            EditHistoryLabelFormatter.nextHeader(for: .undo, entry: reset) == "Next Undo: Reset Edits (Styles)"
        )
        #expect(EditHistoryLabelFormatter.lastCommandReadout(for: reset) == "Reset Edits")
    }

    @Test func lastCommandReadoutIsNilWithoutAnEntry() {
        let readout = EditHistoryLabelFormatter.lastCommandReadout(for: nil)
        #expect(readout == nil)
    }

    // MARK: - EditHistory.valueDetail

    @Test func valueDetailQuotesASingleMarkChange() throws {
        var history = EditHistory()

        let picked = history.record(
            [EditHistoryMarkChange(media: asset, before: .unmarked, after: .pick)],
            label: "Mark Pick"
        )
        let pickEntryID = try #require(history.entries.last?.id)
        let rejected = history.record(
            [EditHistoryMarkChange(media: asset, before: .pick, after: .reject)],
            label: "Mark Reject"
        )
        let rejectEntryID = try #require(history.entries.last?.id)

        #expect(picked)
        #expect(rejected)
        #expect(history.entries.count == 2)
        #expect(history.valueDetail(for: pickEntryID) == "Unmarked → Pick")
        #expect(history.valueDetail(for: rejectEntryID) == "Pick → Reject")
    }

    @Test func valueDetailStaysNilForGradeNoteAndMomentsPatches() throws {
        var history = EditHistory()

        var cropped = Grade()
        cropped.crop = .square
        let recordedGrade = history.record(
            [EditHistoryChange(media: asset, before: Grade(), after: cropped)],
            label: "Change Crop", scope: .picture
        )
        let gradeEntryID = try #require(history.entries.last?.id)

        let recordedNote = history.record(
            [EditHistoryNoteChange(media: asset, before: PostNotes(), after: PostNotes(caption: "Lavender"))],
            label: "Edit Notes"
        )
        let noteEntryID = try #require(history.entries.last?.id)

        let moment = try Moment(
            sourceTime: CMTime(seconds: 3.0, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 5.0, preferredTimescale: 600),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept
        )
        var moments = ClipMoments()
        try moments.upsert(moment)
        let recordedMoments = history.record(
            [EditHistoryChange(
                media: asset, before: Grade(), after: Grade(),
                beforeMoments: ClipMoments(), afterMoments: moments
            )],
            label: "Edit Moments", scope: .timeline
        )
        let momentsEntryID = try #require(history.entries.last?.id)

        #expect(recordedGrade)
        #expect(recordedNote)
        #expect(recordedMoments)
        #expect(history.valueDetail(for: gradeEntryID) == nil)
        #expect(history.valueDetail(for: noteEntryID) == nil)
        #expect(history.valueDetail(for: momentsEntryID) == nil)
    }

    @Test func valueDetailStaysNilForMultiFileMarksAndUnknownEntries() throws {
        var history = EditHistory()

        let recorded = history.record(
            [
                EditHistoryMarkChange(media: asset, before: .unmarked, after: .pick),
                EditHistoryMarkChange(media: other, before: .unmarked, after: .pick),
            ],
            label: "Mark Pick"
        )
        let multiEntryID = try #require(history.entries.last?.id)
        let unknownDetail = history.valueDetail(for: UUID())

        #expect(recorded)
        #expect(history.valueDetail(for: multiEntryID) == nil)
        #expect(unknownDetail == nil)

        let emptyHistory = EditHistory()
        #expect(emptyHistory.valueDetail(for: multiEntryID) == nil)
    }
}
