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

    @Test(.fastTest) func recipePreflightChecksTickedGroups() throws {
        var sourceGrade = Self.gradeWithClickMask()
        sourceGrade.picture.depth = Self.gradeWithDepthBlur().picture.depth
        let recipe = try PortableEditRecipe(
            name: "Depth + Mask",
            grade: sourceGrade,
            groups: [.styles, .picture]
        )

        let stylesOnly = ModelPreflight.evaluateRecipe(
            recipe,
            groups: [.styles],
            fileCount: 3,
            statusForModel: { _ in .notInstalled }
        )
        #expect(stylesOnly.missingModelIDs == [ModelPreflight.subjectMasksModelID])
        #expect(stylesOnly.blockingMode == .full(totalCount: 3))

        let pictureOnly = ModelPreflight.evaluateRecipe(
            recipe,
            groups: [.picture],
            fileCount: 3,
            statusForModel: { _ in .notInstalled }
        )
        #expect(pictureOnly.missingModelIDs == [ModelPreflight.depthModelID])

        let audioOnly = ModelPreflight.evaluateRecipe(
            recipe,
            groups: [.audio],
            fileCount: 3,
            statusForModel: { _ in .notInstalled }
        )
        #expect(audioOnly.isReady)
    }

    @Test(.fastTest) func recipeWithImportedLUTAndDepthMaskStillDetectsDepthModel() throws {
        let tempLUT = FileManager.default.temporaryDirectory
            .appending(path: "lutty-preflight-test-\(UUID().uuidString).cube")
        let cubeText = """
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        try Data(cubeText.utf8).write(to: tempLUT)
        defer { try? FileManager.default.removeItem(at: tempLUT) }

        var grade = Grade()
        var layer = StyleLayerDecision(name: "Imported LUT Depth Mask")
        layer.styleKey = tempLUT.path
        layer.mask = .smart
        layer.smartMask = SmartMaskConfig(kind: .depth)
        grade.styleLayers = [layer]

        let recipe = try PortableEditRecipe(
            name: "LUT + Depth Mask",
            grade: grade,
            groups: [.styles]
        )
        #expect(recipe.usesImportedStyles)
        #expect(recipe.hasDepthSmartMasks)

        let report = ModelPreflight.evaluateRecipe(
            recipe,
            groups: [.styles],
            fileCount: 2,
            statusForModel: { _ in .notInstalled }
        )
        #expect(report.isFullyBlocked)
        #expect(report.missingModelIDs == [ModelPreflight.depthModelID])
    }

    @Test(.fastTest) func skippedGraphNodesWithClickMaskOrDepthDoNotBlockPreflight() throws {
        let clickStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: Self.gradeWithClickMask(),
            title: "Add Click Mask"
        ))
        let depthStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: Self.gradeWithDepthBlur(),
            title: "Add Depth Blur"
        ))

        var graph = WorkflowGraph.fromLinear(steps: [clickStep, depthStep])
        let enabledWorkflow = AutomationWorkflow(name: "Enabled Graph", graph: graph)
        let enabledReport = ModelPreflight.evaluateWorkflow(
            enabledWorkflow,
            fileCount: 2,
            statusForModel: { _ in .notInstalled }
        )
        #expect(enabledReport.missingModelIDs == [ModelPreflight.subjectMasksModelID, ModelPreflight.depthModelID])

        // Disable both ML step nodes; skipped nodes must not trigger missing-model blockers.
        for node in graph.nodes where !node.isInput {
            try graph.setEnabled(false, forNode: node.id)
        }
        let skippedWorkflow = AutomationWorkflow(name: "Skipped Graph", graph: graph)
        let skippedReport = ModelPreflight.evaluateWorkflow(
            skippedWorkflow,
            fileCount: 2,
            statusForModel: { _ in .notInstalled }
        )
        #expect(skippedReport.isReady)
        #expect(skippedReport.missing.isEmpty)
        #expect(skippedReport.blockingMode == .none)
    }

    @Test(.fastTest) func textOverlayContainingDepthJSONKeysDoesNotFalsePositive() throws {
        var after = Grade()
        var overlay = TextOverlay(kind: .text)
        overlay.content = #"{"depth": {"blur": 0.5}, "kind":"depth"}"#
        after.textOverlays = [overlay]

        let textStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: after,
            title: "Add JSON Text Overlay"
        ))
        let clearDepthStep = try #require(try AutomationStep.capture(
            before: Self.gradeWithDepthBlur(),
            after: Grade(),
            title: "Clear Depth Effects"
        ))
        let workflow = AutomationWorkflow(name: "Text + Clear Depth", steps: [textStep, clearDepthStep])
        let report = ModelPreflight.evaluateWorkflow(
            workflow,
            fileCount: 3,
            statusForModel: { _ in .notInstalled }
        )
        #expect(report.isReady)
        #expect(report.missing.isEmpty)
    }
}
