import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RetouchEditingTests {
    private let asset = URL(fileURLWithPath: "/photos/example.png")

    private func spot() throws -> RetouchSpot {
        try RetouchSpot(mode: .clone, center: CGPoint(x: 0.35, y: 0.5), radius: 0.05,
                        sourceOffset: CGPoint(x: 0.35, y: 0))
    }

    @Test func historyKeepsIndependentPictureAdjustmentsAndInvalidatesAuto() throws {
        var before = Grade()
        before.autoMode = .auto
        before.autoAdjustment = .init(mode: .auto, scope: .still, sampleCount: 1)
        var after = before
        after.retouch = [try spot()]
        #expect(after.autoAdjustment == nil)
        let change = EditHistoryChange(media: asset, before: before, after: after)
        #expect(change.inferredScope == .picture)
        #expect(change.inferredLabel == "Add Retouch Spot")
        var history = EditHistory()
        history.record([change], label: change.inferredLabel, scope: .picture)
        var adjusted = after
        adjusted.picture.warmth = 0.25
        let undo = try #require(history.perform(.undo, current: { _ in adjusted }) { _ in .unmarked })
        let restored = try #require(undo.grades[asset])
        #expect(restored.retouch.isEmpty)
        #expect(restored.picture == adjusted.picture)
        let redo = try #require(history.perform(.redo, current: { _ in restored }) { _ in .unmarked })
        #expect(redo.grades[asset]?.retouch == after.retouch)
    }

    @Test func workflowReplaysRetouchAndRefusesConflictsAndOldLabels() throws {
        let original = Grade()
        var edited = original
        edited.retouch = [try spot()]
        let capture = try AutomationStep.capture(before: original, after: edited, title: "Add spot")
        let step = try #require(capture)
        let encoded = try JSONEncoder().encode(AutomationWorkflow(name: "Retouch", steps: [step]))
        let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        #expect(workflow.version == 7)
        let prepared = try workflow.prepared(availableStyles: [:])
        #expect(try prepared.apply(to: original, isVideo: false).retouch == edited.retouch)
        #expect(try prepared.apply(to: edited, isVideo: false).retouch == edited.retouch)
        var conflicting = original
        conflicting.retouch = [try spot()]
        #expect(throws: LuttyError.self) { try prepared.apply(to: conflicting, isVideo: false) }
        #expect(throws: LuttyError.self) { try prepared.apply(to: original, isVideo: true) }

        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["version"] = 6
        let mislabeled = try JSONDecoder().decode(AutomationWorkflow.self,
                                                 from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: LuttyError.self) { try mislabeled.validate() }
    }

    @Test func portablePictureRecipeLeavesTargetSpotsInPlace() throws {
        var source = Grade()
        source.retouch = [try spot()]
        source.picture.warmth = 0.25
        let recipe = try PortableEditRecipe(name: "Warm", grade: source, groups: [.picture])
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any]
        #expect(object?["retouch"] == nil)
        var target = Grade()
        target.retouch = [try spot()]
        let applied = try recipe.applying(to: target, groups: [.picture], availableStyles: [:])
        #expect(applied.retouch == target.retouch)
        #expect(applied.picture == source.picture)
    }

    @Test func autoSamplesUseTheSameRetouchedInputAsRendering() throws {
        let source = CIImage(color: CIColor(red: 0.5, green: 0.6, blue: 0.7))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let blemish = CIImage(color: .black).cropped(to: CGRect(x: 21, y: 31, width: 2, height: 2))
        let image = blemish.composited(over: source)
        let engine = GradeEngine()
        let neutral = Grade()
        var edited = neutral
        edited.retouch = [try spot()]
        let before = engine.measureFrameSamples(image, with: neutral)
        let after = engine.measureFrameSamples(image, with: edited)
        let cleaned = engine.retouched(image, spots: edited.retouch)
        #expect(before != after)
        #expect(after == engine.measureFrameSamples(cleaned, with: neutral))
    }
}
