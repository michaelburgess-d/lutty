import Foundation
import LuttyCore
import Testing
import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibraryReferenceTests {
    @Test func unrelatedEditsAndHistoryKeepUnavailableStyles() throws {
        let file = URL(fileURLWithPath: "/clips/one.mov")
        var original = Grade()
        original.unresolvedCreativeStyle = "/styles/creative.cube"
        original.unresolvedTechnicalStyle = "/styles/input.cube"

        var adjusted = original
        adjusted.picture.exposure = 0.5
        var cleared = adjusted
        cleared.look = nil
        cleared.technicalLook = nil

        var history = EditHistory()
        history.record([.init(media: file, before: original, after: adjusted)], label: "Exposure", scope: .styles)
        let recorded = history.record([.init(media: file, before: adjusted, after: cleared)],
                                      label: "Clear Styles", scope: .styles)
        #expect(recorded)

        let undo = try #require(history.perform(.undo, current: { _ in cleared }) { _ in .unmarked })
        let reopened = try #require(undo.grades[file])
        #expect(reopened.unresolvedCreativeStyle == original.unresolvedCreativeStyle)
        #expect(reopened.unresolvedTechnicalStyle == original.unresolvedTechnicalStyle)
        #expect(reopened.picture.exposure == 0.5)

        let redo = try #require(history.perform(.redo, current: { _ in reopened }) { _ in .unmarked })
        #expect(redo.grades[file]?.unresolvedCreativeStyle == nil)
        #expect(redo.grades[file]?.unresolvedTechnicalStyle == nil)
    }

    @Test func explicitMissingStyleClearReplaysWithoutTheLUT() throws {
        var original = Grade()
        original.unresolvedCreativeStyle = "/styles/creative.cube"
        original.unresolvedTechnicalStyle = "/styles/input.cube"
        var cleared = original
        cleared.look = nil
        cleared.technicalLook = nil

        let captured = try AutomationStep.capture(before: original, after: cleared, title: "Clear Styles")
        let step = try #require(captured)
        let workflow = AutomationWorkflow(name: "Clear Styles", steps: [step])
        let prepared = try workflow.prepared(availableStyles: [:])
        let result = try prepared.apply(to: original, isVideo: true)
        #expect(result.unresolvedCreativeStyle == nil)
        #expect(result.unresolvedTechnicalStyle == nil)
    }

    @Test func relinkRetargetsRedoWithoutResettingHistory() throws {
        let old = URL(fileURLWithPath: "/photos/missing.png")
        let replacement = URL(fileURLWithPath: "/photos/now.png")
        let original = Grade()
        var updated = original
        updated.picture.exposure = 0.75
        var history = EditHistory()
        history.record([.init(media: old, before: original, after: updated)], label: "Exposure", scope: .styles)
        let undo = try #require(history.perform(.undo, current: { _ in updated }) { _ in .unmarked })
        history.relink(from: old, to: replacement)
        let redoResult = history.perform(.redo, current: { file in
            file == replacement ? undo.grades[old] : nil
        }, currentMark: { _ in .unmarked })
        let redo = try #require(redoResult)
        #expect(redo.entries.first?.media == [replacement])
        #expect(redo.grades[replacement]?.picture.exposure == 0.75)
        #expect(redo.grades[old] == nil)
    }
}
