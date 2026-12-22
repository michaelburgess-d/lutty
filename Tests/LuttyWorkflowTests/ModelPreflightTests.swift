import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.timeLimit(.minutes(1)))
struct ModelPreflightTests {
    private static func gradeWithClickMask() -> Grade {
        var grade = Grade()
        var layer = StyleLayerDecision(name: "Click Layer")
        layer.mask = .smart
        layer.smartMask = SmartMaskConfig(
            kind: .click,
            prompts: [SmartMaskPrompt(kind: .point(x: 0.5, y: 0.5, positive: true))]
        )
        grade.styleLayers = [layer]
        return grade
    }

    private static func gradeWithDepthBlur() -> Grade {
        var grade = Grade()
        var depth = DepthAdjustments()
        depth.blur.amount = 0.6
        grade.picture.depth = depth
        return grade
    }

    @Test(.fastTest) func partialBlockingReportsReadyAndSkippedCountsAccurately() {
        var items: [(fileID: String, grade: Grade)] = []
        for i in 0..<8 {
            items.append(("clean-\(i).jpg", Grade()))
        }
        for i in 0..<4 {
            items.append(("masked-\(i).jpg", Self.gradeWithClickMask()))
        }
        let report = ModelPreflight.evaluateGrades(
            items,
            statusForModel: { _ in .notInstalled },
            isOffline: false
        )
        #expect(report.isPartiallyBlocked)
        #expect(!report.isFullyBlocked)
        #expect(report.blockingMode == .partial(readyCount: 8, skippedCount: 4, totalCount: 12))
        #expect(report.partialActionTitle(verb: "Export") == "Export 8 of 12 — 4 need the model")
        #expect(report.blockedFileIDs == Set((0..<4).map { "masked-\($0).jpg" }))
        #expect(!report.isFileBlocked("clean-0.jpg"))
        #expect(report.isFileBlocked("masked-2.jpg"))
        let allIDs = items.map(\.fileID)
        #expect(report.readyFileIDs(from: allIDs) == (0..<8).map { "clean-\($0).jpg" })
    }

    @Test(.fastTest) func skippedGraphNodesWithClickMaskOrDepthDoNotBlockPreflight() throws {
        let subject = ModelPreflight.subjectMasksModelID, depth = ModelPreflight.depthModelID
        func missing(_ workflow: AutomationWorkflow) -> [String] {
            let report = ModelPreflight.evaluateWorkflow(workflow, fileCount: 2, statusForModel: { _ in .notInstalled })
            #expect(report.isReady == report.missingModelIDs.isEmpty)
            #expect((report.blockingMode == .none) == report.missingModelIDs.isEmpty)
            return report.missingModelIDs
        }
        func step(_ title: String, from before: Grade = Grade(), to after: Grade) throws -> AutomationStep {
            try #require(try AutomationStep.capture(before: before, after: after, title: title))
        }

        // Steps that are switched off need nothing.
        var graph = WorkflowGraph.fromLinear(steps: [try step("Add Click Mask", to: Self.gradeWithClickMask()),
                                                     try step("Add Depth Blur", to: Self.gradeWithDepthBlur())])
        #expect(missing(AutomationWorkflow(name: "Enabled Graph", graph: graph)) == [subject, depth])
        for node in graph.nodes where !node.isInput {
            try graph.setEnabled(false, forNode: node.id)
        }
        #expect(missing(AutomationWorkflow(name: "Skipped Graph", graph: graph)) == [])

        // Neither do steps that take depth away, or a text that only looks like a depth setting.
        var labelled = Grade()
        var overlay = TextOverlay(kind: .text)
        overlay.content = #"{"depth": {"blur": 0.5}, "kind":"depth"}"#
        labelled.textOverlays = [overlay]
        #expect(missing(AutomationWorkflow(name: "Text + Clear Depth", steps: [
            try step("Add JSON Text Overlay", to: labelled),
            try step("Clear Depth Effects", from: Self.gradeWithDepthBlur(), to: Grade()),
        ])) == [])

        // A recipe needs what its ticked groups use.
        var both = Self.gradeWithClickMask()
        both.picture.depth = Self.gradeWithDepthBlur().picture.depth
        let recipe = try PortableEditRecipe(name: "Depth + Mask", grade: both, groups: [.styles, .picture])

        // An imported look doesn't hide the depth mask it is applied through.
        let lut = FileManager.default.temporaryDirectory.appending(path: "lutty-preflight-test-\(UUID().uuidString).cube")
        defer { try? FileManager.default.removeItem(at: lut) }
        try Data("""
            LUT_3D_SIZE 2
            0 0 0
            1 0 0
            0 1 0
            1 1 0
            0 0 1
            1 0 1
            0 1 1
            1 1 1
            """.utf8).write(to: lut)
        var masked = Grade()
        var layer = StyleLayerDecision(name: "Imported LUT Depth Mask")
        layer.styleKey = lut.path
        layer.mask = .smart
        layer.smartMask = SmartMaskConfig(kind: .depth)
        masked.styleLayers = [layer]
        let imported = try PortableEditRecipe(name: "LUT + Depth Mask", grade: masked, groups: [.styles])
        #expect(imported.usesImportedStyles)
        #expect(imported.hasDepthSmartMasks)

        let needs: [(recipe: PortableEditRecipe, group: RecipeGroup, models: [String])] = [
            (recipe, .styles, [subject]), (recipe, .picture, [depth]), (recipe, .audio, []), (imported, .styles, [depth]),
        ]
        for (recipe, group, needed) in needs {
            let report = ModelPreflight.evaluateRecipe(recipe, groups: [group], fileCount: 3,
                                                       statusForModel: { _ in .notInstalled })
            #expect(report.missingModelIDs == needed, "\(recipe.name), \(group)")
            #expect(report.blockingMode == (needed.isEmpty ? .none : .full(totalCount: 3)), "\(recipe.name), \(group)")
        }
    }
}
