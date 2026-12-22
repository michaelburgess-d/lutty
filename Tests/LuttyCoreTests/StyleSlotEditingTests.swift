import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

// A legacy look shown as the bottom Style Layers row: a strength drag keeps the look's slot, so its darktable
// exposure stays on scene light, and is one Undo entry; other changes promote it. Tiny generated rows only.

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StyleSlotEditingTests {
    private let asset = URL(fileURLWithPath: "/clips/log.mov")
    private let key = "/styles/plus.dtstyle"
    private let slotID = UUID()

    /// A grade saved before style layers: S-Log3 scene rendering with the look in its slot.
    private func legacyGrade(_ style: Cube) -> Grade {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        grade.look = style
        grade.strength = 1
        grade.layerStyles[key] = style
        grade.styleLayers = [StyleLayerDecision(name: "Warm", styleKey: StockLook.warm.rawValue, strength: 0.3)]
        return grade
    }

    private func slot(of grade: Grade) -> StyleLayerDecision {
        StyleLayerDecision(id: slotID, name: grade.look?.title ?? "", styleKey: key, strength: grade.strength)
    }

    @Test func strengthDragKeepsTheSlotsSceneExposureAsOneUndoEntry() throws {
        let style = try DarktableFixture.plusOneStop()
        #expect(style.sceneExposureGain == 2)
        let original = legacyGrade(style)
        var grade = original
        var history = EditHistory()
        let start = ContinuousClock.now
        // One held drag over 900 ms, through the displayed list as the slider binding writes it.
        for (step, value) in [0.8, 0.6, 0.5].enumerated() {
            let legacy = slot(of: grade)
            var row = legacy
            row.strength = value
            let next = try #require(StyleStackEditing.committing([row] + grade.styleLayers, slot: legacy,
                                                                 promotedID: UUID(), to: grade))
            #expect(next.look?.id == style.id && next.strength == value && next.styleLayers == original.styleLayers)
            let mergeKey = try #require(StyleStackEditing.slotStrengthEditKey(from: grade, to: next))
            history.record([.init(media: asset, before: grade, after: next)], label: "Edit Style Layers",
                           scope: .styles, coalescingKey: mergeKey, gesture: 7,
                           at: start.advanced(by: .milliseconds(450 * step)))
            grade = next
        }
        #expect(history.entries.count == 1)

        // The kept slot renders as the old grade at the new strength; the promoted layer is a different picture.
        let engine = GradeEngine()
        let ramp = pixelRow([0.3, 0.41, 0.5, 0.6, 0.7].map(grey))
        var expected = original
        expected.strength = 0.5
        let kept = engine.readRow(engine.render(ramp, with: grade))
        #expect(largestDifference(kept, engine.readRow(engine.render(ramp, with: expected))) < 1e-5)
        var promoted = original
        promoted.look = nil
        promoted.styleLayers.insert(StyleLayerDecision(name: style.title, styleKey: key, strength: 0.5), at: 0)
        #expect(largestDifference(kept, engine.readRow(engine.render(ramp, with: promoted))) > 0.002)

        // Undo restores the look at full strength in one step; Redo brings the drag back.
        let undo = try #require(history.perform(.undo, current: { _ in grade }) { _ in .unmarked })
        let restored = try #require(undo.grades[asset])
        #expect(restored.look?.id == style.id && restored.strength == 1 && restored.styleLayers == original.styleLayers)
        #expect(history.perform(.undo, current: { _ in restored }, currentMark: { _ in .unmarked }) == nil)
        let redo = try #require(history.perform(.redo, current: { _ in restored }) { _ in .unmarked })
        let redone = try #require(redo.grades[asset])
        #expect(redone.look?.id == style.id && redone.strength == 0.5)
    }
}
