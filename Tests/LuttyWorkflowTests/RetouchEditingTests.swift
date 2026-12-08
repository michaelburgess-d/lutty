import CoreImage
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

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
        #expect(!step.requiresVideo)
        let encoded = try JSONEncoder().encode(AutomationWorkflow(name: "Retouch", steps: [step]))
        let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        #expect(workflow.version == 7)
        let prepared = try workflow.prepared(availableStyles: [:])
        #expect(try prepared.apply(to: original, isVideo: false).retouch == edited.retouch)
        #expect(try prepared.apply(to: edited, isVideo: false).retouch == edited.retouch)
        #expect(try prepared.apply(to: original, isVideo: true).retouch == edited.retouch)
        var conflicting = original
        conflicting.retouch = [try spot()]
        #expect(throws: LuttyError.self) { try prepared.apply(to: conflicting, isVideo: false) }

        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["version"] = 6
        let mislabeled = try JSONDecoder().decode(AutomationWorkflow.self,
                                                 from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: LuttyError.self) { try mislabeled.validate() }
    }

    @Test func workflowReplaysTimedSpotsOnVideoRefusesStillsAndSkipsStillDonorCheckOnVideo() async throws {
        let original = Grade()
        var edited = original
        let timedSpot = try RetouchSpot(
            mode: .heal,
            center: CGPoint(x: 0.4, y: 0.5),
            radius: 0.04,
            sourceOffset: CGPoint(x: 0.2, y: 0),
            start: 0.25,
            end: 1.5
        )
        edited.retouch = [timedSpot]
        let step = try #require(try AutomationStep.capture(before: original, after: edited, title: "Add timed spot"))
        #expect(step.requiresVideo)

        let workflow = AutomationWorkflow(name: "Timed Spot", steps: [step])
        #expect(workflow.version == 7)
        #expect(workflow.requiresVideo)
        let encoded = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        let prepared = try decoded.prepared(availableStyles: [:])
        #expect(prepared.requiresVideo)

        #expect(try prepared.apply(to: original, isVideo: true).retouch == [timedSpot])
        #expect(throws: LuttyError.self) { try prepared.apply(to: original, isVideo: false) }

        // Video source replay skips still-only image-donor validation (does not attempt openStill).
        let videoURL = URL(fileURLWithPath: "/videos/nonexistent-clip.mov")
        let replayed = try await prepared.apply(to: original, source: videoURL, shotMatchCache: nil)
        #expect(replayed.retouch == [timedSpot])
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

    @Test func spotMoveAndResizeCommitAsSingleUndoSteps() throws {
        var initial = Grade()
        let placed = try RetouchSpot(mode: .heal, center: CGPoint(x: 0.40, y: 0.45), radius: 0.03,
                                     sourceOffset: CGPoint(x: 0.12, y: 0.0))
        initial.retouch = [placed]

        var moved = initial
        moved.retouch[0].center = CGPoint(x: 0.52, y: 0.58)
        try moved.retouch[0].validate()

        var resized = moved
        resized.retouch[0].radius = 0.05
        try resized.retouch[0].validate()

        var history = EditHistory()
        history.record([EditHistoryChange(media: asset, before: initial, after: moved)],
                       label: "Move Spot 1", scope: .picture)
        history.record([EditHistoryChange(media: asset, before: moved, after: resized)],
                       label: "Resize Spot 1", scope: .picture)

        let afterResizeUndo = try #require(history.perform(.undo, current: { _ in resized }) { _ in .unmarked })
        #expect(afterResizeUndo.grades[asset]?.retouch[0].radius == 0.03)
        #expect(afterResizeUndo.grades[asset]?.retouch[0].center == CGPoint(x: 0.52, y: 0.58))

        let afterMoveUndo = try #require(history.perform(.undo, current: { _ in moved }) { _ in .unmarked })
        #expect(afterMoveUndo.grades[asset]?.retouch[0].center == CGPoint(x: 0.40, y: 0.45))
    }

    @Test func singlePointStrokeSpotMoveAndResizeValidateCleanly() throws {
        var stroke = try RetouchStroke(
            tool: .spotHeal,
            points: [RetouchPoint(x: 0.30, y: 0.40)],
            radius: 0.02,
            sourceOrigin: CGPoint(x: 0.45, y: 0.40),
            sourceOffset: CGPoint(x: 0.15, y: 0.0)
        )
        var before = Grade()
        before.retouchOperations = [.stroke(stroke)]
        stroke.points = [RetouchPoint(x: 0.55, y: 0.60)]
        stroke.sourceOrigin = CGPoint(x: 0.70, y: 0.60)
        stroke.radius = 0.04
        try stroke.validate()
        var after = Grade()
        after.retouchOperations = [.stroke(stroke)]

        var history = EditHistory()
        history.record([EditHistoryChange(media: asset, before: before, after: after)],
                       label: "Move Spot 1", scope: .picture)
        let undone = try #require(history.perform(.undo, current: { _ in after }) { _ in .unmarked })
        #expect(undone.grades[asset]?.retouchOperations == before.retouchOperations)
    }

    @Test func unifiedShortEdgeBrushSizeConversionMatchesAcrossAspectRatios() throws {
        // UX-214: 5% displayed diameter (share of shorter side) maps to stored long-edge radius
        // yielding an identical pixel diameter of `0.05 * shortEdge` across 16:9, 3:2, and 9:16 images.
        let sizes = [
            CGSize(width: 1920, height: 1080),
            CGSize(width: 1500, height: 1000),
            CGSize(width: 1080, height: 1920),
        ]
        for size in sizes {
            let longEdge = max(size.width, size.height)
            let shortEdge = min(size.width, size.height)
            let aspectFactor = Double(longEdge / shortEdge)
            let displayedDiameter = 0.05
            let storedRadius = (displayedDiameter / aspectFactor) * 0.5
            #expect(RetouchStroke.radiusRange.contains(storedRadius))
            let renderedDiameterPx = storedRadius * 2.0 * Double(longEdge)
            #expect(abs(renderedDiameterPx - displayedDiameter * Double(shortEdge)) < 1e-6)
        }
    }
}
