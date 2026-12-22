import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

/// Undo/Redo label formatting (`EditHistoryLabelFormatter`) and History row second-line detail (`EditHistory.valueDetail`).
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditHistoryLabelFormatterTests {
    private let asset = URL(fileURLWithPath: "/clips/Lavender-Rec709.mov")
    private let other = URL(fileURLWithPath: "/clips/Sony-a7IV.ARW")
    private let third = URL(fileURLWithPath: "/clips/Warm.ARW")

    private func entry(label: String, scope: EditScope, media: [URL]) -> EditHistoryEntry {
        EditHistoryEntry(id: UUID(), sequence: 1, scope: scope, label: label, media: media, isApplied: true)
    }

    @Test func labelFormatterHandlesSingleMultiEmptyAndNilEntries() {
        let single = entry(label: "Change Crop", scope: .picture, media: [asset])
        #expect(EditHistoryLabelFormatter.targetSummary(for: single) == "Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.actionTitle(for: single) == "Change Crop · Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.title(for: .undo, entry: single) == "Undo Change Crop · Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.title(for: .redo, entry: single) == "Redo Change Crop · Lavender-Rec709.mov")
        #expect(EditHistoryLabelFormatter.nextHeader(for: .undo, entry: single) == "Next Undo: Change Crop · Lavender-Rec709.mov (TouchUp & Frame)")
        #expect(EditHistoryLabelFormatter.nextHeader(for: .redo, entry: single) == "Next Redo: Change Crop · Lavender-Rec709.mov (TouchUp & Frame)")
        #expect(EditHistoryLabelFormatter.lastCommandReadout(for: single) == "Change Crop · Lavender-Rec709.mov")

        let twoFiles = entry(label: "Mark Pick", scope: .media, media: [asset, other])
        let threeFiles = entry(label: "Mark Pick", scope: .media, media: [asset, other, third])
        #expect(EditHistoryLabelFormatter.targetSummary(for: twoFiles) == "2 files")
        #expect(EditHistoryLabelFormatter.targetSummary(for: threeFiles) == "3 files")
        #expect(EditHistoryLabelFormatter.title(for: .undo, entry: threeFiles) == "Undo Mark Pick · 3 files")
        #expect(EditHistoryLabelFormatter.nextHeader(for: .undo, entry: threeFiles) == "Next Undo: Mark Pick · 3 files (Media)")

        let noFiles = entry(label: "Reset Edits", scope: .styles, media: [])
        #expect(EditHistoryLabelFormatter.targetSummary(for: noFiles).isEmpty)
        #expect(EditHistoryLabelFormatter.actionTitle(for: noFiles) == "Reset Edits")
        #expect(EditHistoryLabelFormatter.title(for: .undo, entry: noFiles) == "Undo Reset Edits")
        #expect(EditHistoryLabelFormatter.nextHeader(for: .undo, entry: noFiles) == "Next Undo: Reset Edits (Styles)")
        #expect(EditHistoryLabelFormatter.lastCommandReadout(for: noFiles) == "Reset Edits")
        #expect(EditHistoryLabelFormatter.lastCommandReadout(for: nil) == nil)
    }

    @Test func valueDetailQuotesSingleFileMarkTransitionsAndStaysNilElsewhere() throws {
        var history = EditHistory()

        let recordedPick = history.record([EditHistoryMarkChange(media: asset, before: .unmarked, after: .pick)], label: "Mark Pick")
        #expect(recordedPick)
        let pickEntryID = try #require(history.entries.last?.id)
        let recordedReject = history.record([EditHistoryMarkChange(media: asset, before: .pick, after: .reject)], label: "Mark Reject")
        #expect(recordedReject)
        let rejectEntryID = try #require(history.entries.last?.id)
        #expect(history.valueDetail(for: pickEntryID) == "Unmarked → Pick")
        #expect(history.valueDetail(for: rejectEntryID) == "Pick → Reject")

        // Grade, note, moments, multi-file marks, unknown IDs, and empty history return nil.
        var cropped = Grade()
        cropped.crop = .square
        let recordedCrop = history.record([EditHistoryChange(media: asset, before: Grade(), after: cropped)], label: "Change Crop", scope: .picture)
        #expect(recordedCrop)
        let gradeEntryID = try #require(history.entries.last?.id)

        let recordedNote = history.record([EditHistoryNoteChange(media: asset, before: PostNotes(), after: PostNotes(caption: "Lavender"))], label: "Edit Notes")
        #expect(recordedNote)
        let noteEntryID = try #require(history.entries.last?.id)

        let moment = try Moment(
            sourceTime: CMTime(seconds: 3.0, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 5.0, preferredTimescale: 600),
            origin: .user, score: 1.0, reasons: [.manual], state: .kept
        )
        var moments = ClipMoments()
        try moments.upsert(moment)
        let recordedMoments = history.record(
            [EditHistoryChange(media: asset, before: Grade(), after: Grade(), beforeMoments: ClipMoments(), afterMoments: moments)],
            label: "Edit Moments", scope: .timeline
        )
        #expect(recordedMoments)
        let momentsEntryID = try #require(history.entries.last?.id)

        let recordedMulti = history.record([
            EditHistoryMarkChange(media: asset, before: .unmarked, after: .pick),
            EditHistoryMarkChange(media: other, before: .unmarked, after: .pick),
        ], label: "Mark Pick")
        #expect(recordedMulti)
        let multiEntryID = try #require(history.entries.last?.id)

        #expect(history.valueDetail(for: gradeEntryID) == nil)
        #expect(history.valueDetail(for: noteEntryID) == nil)
        #expect(history.valueDetail(for: momentsEntryID) == nil)
        #expect(history.valueDetail(for: multiEntryID) == nil)
        #expect(history.valueDetail(for: UUID()) == nil)
        #expect(EditHistory().valueDetail(for: pickEntryID) == nil)
    }
}
