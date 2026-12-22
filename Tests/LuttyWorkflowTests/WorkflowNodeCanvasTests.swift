import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkflowNodeCanvasTests {
    // MARK: - Helpers

    private static func exposureStep(title: String = "Exposure", value: Double = 0.5) throws -> AutomationStep {
        var after = Grade()
        after.picture.exposure = value
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    private static func saturationStep(title: String = "Saturation", value: Double = 0.3) throws -> AutomationStep {
        var after = Grade()
        after.picture.saturation = value
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    private static func styleStep(title: String = "Warm Style", stock: StockLook = .warm, strength: Double = 0.75) throws -> AutomationStep {
        var after = Grade()
        after.look = Cube(stock: stock)
        after.strength = strength
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    private static func videoTimelineStep(title: String = "Video Split") throws -> AutomationStep {
        var after = Grade()
        _ = after.timeline.split(at: 2, sourceDuration: 10)
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    // MARK: - 4. WorkflowGraphUndoStack

    @Test func undoStackSupportsUndoRedoCoalescingAndBoundedCapacity() throws {
        let g0 = WorkflowGraph.fromLinear(steps: [try Self.exposureStep(title: "S0", value: 0.1)])
        let g1 = WorkflowGraph.fromLinear(steps: [try Self.exposureStep(title: "S1", value: 0.2)])
        let g2 = WorkflowGraph.fromLinear(steps: [try Self.exposureStep(title: "S2", value: 0.3)])
        let g3 = WorkflowGraph.fromLinear(steps: [try Self.exposureStep(title: "S3", value: 0.4)])
        let g4 = WorkflowGraph.fromLinear(steps: [try Self.exposureStep(title: "S4", value: 0.5)])

        var stack = WorkflowGraphUndoStack(maxEntries: 3)
        #expect(!stack.canUndo && !stack.canRedo)
        #expect(stack.undoCount == 0 && stack.redoCount == 0)
        #expect(stack.undo(current: g0) == nil)
        #expect(stack.redo(current: g0) == nil)

        // Basic record -> undo -> redo.
        stack.record(before: g0, label: "Add S1")
        #expect(stack.canUndo && !stack.canRedo)
        #expect(stack.undoCount == 1 && stack.undoLabel == "Add S1")

        let undoneResult = stack.undo(current: g1)
        let undone = try #require(undoneResult)
        #expect(undone == g0)
        #expect(!stack.canUndo && stack.canRedo)
        #expect(stack.redoCount == 1 && stack.redoLabel == "Add S1")

        let redoneResult = stack.redo(current: g0)
        let redone = try #require(redoneResult)
        #expect(redone == g1)
        #expect(stack.canUndo && !stack.canRedo)

        // New edit clears redo stack.
        _ = stack.undo(current: g1)
        #expect(stack.canRedo)
        stack.record(before: g0, label: "Branch Edit")
        #expect(!stack.canRedo && stack.redoCount == 0)

        // Coalescing preserves earliest `before` snapshot and refreshes label.
        stack.clear()
        stack.record(before: g0, label: "Edit Condition (1)", coalesceKey: "cond-1")
        stack.record(before: g1, label: "Edit Condition (2)", coalesceKey: "cond-1")
        stack.record(before: g2, label: "Edit Condition (3)", coalesceKey: "cond-1")
        #expect(stack.undoCount == 1)
        #expect(stack.undoLabel == "Edit Condition (3)")
        let coalescedResult = stack.undo(current: g3)
        let afterCoalescedUndo = try #require(coalescedResult)
        #expect(afterCoalescedUndo == g0)

        // Different coalesceKey or nil pushes a separate entry.
        stack.clear()
        stack.record(before: g0, label: "E1", coalesceKey: "k1")
        stack.record(before: g1, label: "E2", coalesceKey: "k2")
        stack.record(before: g2, label: "E3", coalesceKey: nil)
        #expect(stack.undoCount == 3)

        // Bounded capacity (maxEntries = 3): 4th entry drops oldest (g0).
        stack.record(before: g3, label: "E4", coalesceKey: nil)
        #expect(stack.undoCount == 3)
        #expect(stack.undo(current: g4) == g3)
        #expect(stack.undo(current: g3) == g2)
        #expect(stack.undo(current: g2) == g1)
        #expect(stack.undo(current: g1) == nil)
    }

    // MARK: - 6. WorkflowGraph.spliceExistingNode

    @Test func spliceExistingNodeRelocatesHealsAndRejectsInvalidOrCyclicSplices() throws {
        let stepA = try Self.exposureStep(title: "A", value: 0.2)
        let stepB = try Self.saturationStep(title: "B", value: 0.3)
        let stepC = try Self.styleStep(title: "C", stock: .warm, strength: 0.5)

        // Linear chain Input -> A -> B -> C.
        var graph = WorkflowGraph.fromLinear(steps: [stepA, stepB, stepC])
        let inputID = try #require(graph.inputNode?.id)
        let nodeAID = try #require(graph.nodes.first(where: { $0.displayTitle == "A" })?.id)
        let nodeBID = try #require(graph.nodes.first(where: { $0.displayTitle == "B" })?.id)
        let nodeCID = try #require(graph.nodes.first(where: { $0.displayTitle == "C" })?.id)

        // Move B onto Input -> A => Input -> B -> A -> C.
        let edgeInToA = try #require(graph.edges.first(where: { $0.fromNode == inputID && $0.toNode == nodeAID }))
        try graph.spliceExistingNode(nodeBID, ontoEdge: edgeInToA.id)
        try graph.validate()
        #expect(graph.linearEquivalence()?.map(\.title) == ["B", "A", "C"])

        // Move B forward onto A -> C => Input -> A -> B -> C.
        let edgeAToC = try #require(graph.edges.first(where: { $0.fromNode == nodeAID && $0.toNode == nodeCID }))
        try graph.spliceExistingNode(nodeBID, ontoEdge: edgeAToC.id)
        try graph.validate()
        #expect(graph.linearEquivalence()?.map(\.title) == ["A", "B", "C"])

        // Reject self-incident edge without mutating graph.
        let snapshot1 = graph
        let edgeAToB = try #require(graph.edges.first(where: { $0.fromNode == nodeAID && $0.toNode == nodeBID }))
        #expect(throws: LuttyError.self) {
            try graph.spliceExistingNode(nodeBID, ontoEdge: edgeAToB.id)
        }
        #expect(graph == snapshot1)

        // Reject Input node and missing IDs without mutating graph.
        #expect(throws: LuttyError.self) {
            try graph.spliceExistingNode(inputID, ontoEdge: edgeAToB.id)
        }
        #expect(throws: LuttyError.self) {
            try graph.spliceExistingNode(UUID(), ontoEdge: edgeAToB.id)
        }
        #expect(throws: LuttyError.self) {
            try graph.spliceExistingNode(nodeBID, ontoEdge: UUID())
        }
        #expect(graph == snapshot1)

        // Reject cycle creation without mutating graph:
        // Input -> If, If.true -> A, If.false -> B -> C; splicing `If` (via .trueBranch) onto B -> C creates If.false -> B -> If cycle.
        let root = WorkflowNode(kind: .input)
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), title: "If")
        let nA = WorkflowNode(kind: .step(stepA))
        let nB = WorkflowNode(kind: .step(stepB))
        let nC = WorkflowNode(kind: .step(stepC))
        let edgeBToC = WorkflowEdge(fromNode: nB.id, fromPort: .out, toNode: nC.id)
        var branchGraph = WorkflowGraph(
            nodes: [root, ifNode, nA, nB, nC],
            edges: [
                WorkflowEdge(fromNode: root.id, fromPort: .out, toNode: ifNode.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .trueBranch, toNode: nA.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .falseBranch, toNode: nB.id),
                edgeBToC,
            ]
        )
        try branchGraph.validate()
        let branchSnapshot = branchGraph
        do {
            try branchGraph.spliceExistingNode(ifNode.id, ontoEdge: edgeBToC.id, preferredOutputPort: .trueBranch)
            Issue.record("Expected cyclic splice to throw.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription == "Workflow graphs cannot contain cycles.")
        }
        #expect(branchGraph == branchSnapshot)
    }

    // MARK: - 9. Review Findings & Edge-Case Coverage (B1–B4, M1–M10, TG1–TG4)

    @Test func updateSwitchCasesRemapsAndDeletesEdgesByCaseIDPreservingElse() throws {
        let input = WorkflowNode(kind: .input)
        let c0 = WorkflowRouteCase(label: "Photo", condition: .predicate(.mediaKind(.equals, .photo)))
        let c1 = WorkflowRouteCase(label: "Portrait", condition: .predicate(.orientation(.equals, .portrait)))
        let c2 = WorkflowRouteCase(label: "High ISO", condition: .predicate(.iso(.gte(3200))))
        let sw = WorkflowNode(kind: .switchRoute([c0, c1, c2]), title: "Router")

        let t0 = WorkflowNode(kind: .exportPreset(.init(presetID: "whatsapp", kind: .photo)), title: "T0")
        let t1 = WorkflowNode(kind: .exportPreset(.init(presetID: "instagram-reel", kind: .video)), title: "T1")
        let t2 = WorkflowNode(kind: .exportPreset(.init(presetID: "high-def-image", kind: .photo)), title: "T2")
        let tElse = WorkflowNode(kind: .exportPreset(.init(presetID: "youtube-4k", kind: .any)), title: "Else")

        var graph = WorkflowGraph(
            nodes: [input, sw, t0, t1, t2, tElse],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: sw.id),
                WorkflowEdge(fromNode: sw.id, fromPort: .route(0), toNode: t0.id),
                WorkflowEdge(fromNode: sw.id, fromPort: .route(1), toNode: t1.id),
                WorkflowEdge(fromNode: sw.id, fromPort: .route(2), toNode: t2.id),
                WorkflowEdge(fromNode: sw.id, fromPort: .elseBranch, toNode: tElse.id),
            ]
        )
        try graph.validate()

        // Move case 1 up -> [c1, c0, c2]: route(0)->T1, route(1)->T0, route(2)->T2, else->Else.
        try graph.updateSwitchCases(nodeID: sw.id, cases: [c1, c0, c2])
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(0) })?.toNode == t1.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(1) })?.toNode == t0.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(2) })?.toNode == t2.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .elseBranch })?.toNode == tElse.id)

        // Move case 0 down back to [c0, c1, c2].
        try graph.updateSwitchCases(nodeID: sw.id, cases: [c0, c1, c2])
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(0) })?.toNode == t0.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(1) })?.toNode == t1.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(2) })?.toNode == t2.id)

        // Delete case 0 -> [c1, c2]: T0 edge dropped, route(0)->T1, route(1)->T2, else->Else.
        try graph.updateSwitchCases(nodeID: sw.id, cases: [c1, c2])
        #expect(graph.edges.filter { $0.toNode == t0.id }.isEmpty)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(0) })?.toNode == t1.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .route(1) })?.toNode == t2.id)
        #expect(graph.edges.first(where: { $0.fromNode == sw.id && $0.fromPort == .elseBranch })?.toNode == tElse.id)

        // Invalid update (empty cases or duplicate IDs) leaves graph unchanged.
        let snapshot = graph
        #expect(throws: LuttyError.self) {
            try graph.updateSwitchCases(nodeID: sw.id, cases: [])
        }
        #expect(throws: LuttyError.self) {
            try graph.updateSwitchCases(nodeID: sw.id, cases: [c1, c1])
        }
        #expect(graph == snapshot)
    }

    @Test func setLevelActionableCountRunsOnFilesDraftSnapshotUndoAndV1ToV18Upgrade() throws {
        let stepA = try Self.exposureStep(title: "Exposure", value: 0.25)
        var amAfter = AudioEdits()
        amAfter.gainDB = 2.0
        let amEntry = AutomationAudioMatchStep.Entry(
            target: .init(sourcePath: "/tmp/a.mov", relativePath: "a.mov", fileName: "a.mov"),
            clipClass: .ambience,
            disposition: .matched,
            isReference: false,
            before: AudioEdits(),
            after: amAfter
        )
        let am1 = AutomationAudioMatchStep(title: "AM 1", mode: .levels, entries: [amEntry])
        let am2 = AutomationAudioMatchStep(title: "AM 2", mode: .levels, entries: [amEntry])
        let u1 = AutomationUnifyStep(title: "Unify 1", change: .style(.noir))

        // Graph with .step + .audioMatch + .unify does NOT double-count singleton set nodes.
        let linearWithSets = WorkflowGraph.fromLinear(steps: [stepA], unify: [u1], audioMatch: [am1])
        let wf1 = AutomationWorkflow(name: "Sets 1", steps: [stepA], unify: [u1], audioMatch: [am1], graph: linearWithSets)
        try wf1.validate()
        #expect(wf1.actionableCount == 3) // stepA + audioMatch + unify (not 5!)
        #expect(wf1.runsOnFiles)

        // Two audioMatch steps with 1 .audioMatch node counts the 1 extra set step without double counting.
        let wf2 = AutomationWorkflow(name: "Sets 2", steps: [stepA], unify: [u1], audioMatch: [am1, am2], graph: linearWithSets)
        #expect(wf2.actionableCount == 4) // 3 nodes + 1 extra audioMatch

        // Graph with ONLY .input returns actionableCount == 0 and runsOnFiles == false even if audioMatch non-empty.
        let inputOnly = WorkflowGraph(nodes: [WorkflowNode(kind: .input)], edges: [])
        let wfEmptyGraph = AutomationWorkflow(name: "Empty Graph", audioMatch: [am1], graph: inputOnly)
        #expect(wfEmptyGraph.actionableCount == 0)
        #expect(!wfEmptyGraph.runsOnFiles)

        // Graph without .audioMatch node and only .unify node reports runsOnFiles == false even if top-level audioMatch present.
        let unifyOnlyGraph = WorkflowGraph.fromLinear(steps: [], unify: [u1])
        let wfNoAMNode = AutomationWorkflow(name: "No AM Node", unify: [u1], audioMatch: [am1], graph: unifyOnlyGraph)
        #expect(!wfNoAMNode.runsOnFiles)
        #expect(wfNoAMNode.actionableCount == 1)

        // WorkflowDraftSnapshot undo/redo preserves unify/audioMatch/composite arrays alongside graph.
        var undoStack = WorkflowGraphUndoStack()
        let snapBefore = WorkflowDraftSnapshot(graph: linearWithSets, unify: [u1], audioMatch: [am1], composite: [])
        let snapAfter = WorkflowDraftSnapshot(graph: WorkflowGraph.fromLinear(steps: [stepA]), unify: [], audioMatch: [], composite: [])
        undoStack.record(before: snapBefore, label: "Delete Set Nodes")
        let undoneResult = undoStack.undo(current: snapAfter)
        let undone = try #require(undoneResult)
        #expect(undone == snapBefore)
        #expect(undone.audioMatch == [am1] && undone.unify == [u1])
        let redoneResult = undoStack.redo(current: undone)
        let redone = try #require(redoneResult)
        #expect(redone == snapAfter)

        // v1 linear workflow loaded from disk -> mutated with setGraph -> re-encoded at v18 -> decoded -> validated.
        let v1JSON = """
        {
          "id": "\(UUID().uuidString)",
          "version": 1,
          "name": "Legacy V1",
          "steps": [
            {
              "id": "\(stepA.id.uuidString)",
              "title": "Exposure",
              "dependencyNames": {},
              "picture": { "exposure": 0.25 }
            }
          ]
        }
        """
        var loadedV1 = try JSONDecoder().decode(AutomationWorkflow.self, from: Data(v1JSON.utf8))
        #expect(loadedV1.version == 1)
        try loadedV1.validate()

        let input = WorkflowNode(kind: .input)
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let stepNode = WorkflowNode(kind: .step(stepA))
        let branched = WorkflowGraph(
            nodes: [input, ifNode, stepNode],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: ifNode.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .trueBranch, toNode: stepNode.id),
            ]
        )
        loadedV1.setGraph(branched)
        #expect(loadedV1.version == AutomationWorkflow.graphVersion)
        #expect(loadedV1.steps.isEmpty)
        try loadedV1.validate()

        let upgradedData = try JSONEncoder().encode(loadedV1)
        let decodedV18 = try JSONDecoder().decode(AutomationWorkflow.self, from: upgradedData)
        #expect(decodedV18.version == 18)
        #expect(decodedV18.graph == branched)
        try decodedV18.validate()
    }

    @Test func spliceExistingNodeOnMergeAndIfElseDescendants() throws {
        let stepA = try Self.exposureStep(title: "A", value: 0.2)
        let stepB = try Self.saturationStep(title: "B", value: 0.3)

        // Merge with 2 incoming edges spliced onto a downstream edge heals into another Merge,
        // and does not fan-in illegally onto a non-merge downstream node.
        let input = WorkflowNode(kind: .input)
        let branch = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let nA = WorkflowNode(kind: .step(stepA))
        let nB = WorkflowNode(kind: .step(stepB))
        let merge1 = WorkflowNode(kind: .merge, title: "M1")
        let merge2 = WorkflowNode(kind: .merge, title: "M2")
        let exportNode = WorkflowNode(kind: .exportPreset(.init(presetID: "whatsapp", kind: .photo)))
        let edgeM2ToExport = WorkflowEdge(fromNode: merge2.id, fromPort: .out, toNode: exportNode.id)

        var graph = WorkflowGraph(
            nodes: [input, branch, nA, nB, merge1, merge2, exportNode],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: nA.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: nB.id),
                WorkflowEdge(fromNode: nA.id, fromPort: .out, toNode: merge1.id),
                WorkflowEdge(fromNode: nB.id, fromPort: .out, toNode: merge1.id),
                WorkflowEdge(fromNode: merge1.id, fromPort: .out, toNode: merge2.id),
                edgeM2ToExport,
            ]
        )
        try graph.validate()

        // Splice merge1 onto merge2 -> exportNode: nA and nB heal onto merge2 (both allowed on merge2!),
        // and merge1 sits between merge2 and exportNode.
        try graph.spliceExistingNode(merge1.id, ontoEdge: edgeM2ToExport.id)
        try graph.validate()
        #expect(graph.edges.filter { $0.toNode == merge2.id }.count == 2)
        #expect(graph.edges.contains { $0.fromNode == merge2.id && $0.toNode == merge1.id })
        #expect(graph.edges.contains { $0.fromNode == merge1.id && $0.toNode == exportNode.id })

        // Splicing an If/Else node onto an edge inside its .trueBranch descendant via .falseBranch creates a cycle and is rejected.
        let root = WorkflowNode(kind: .input)
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let t1 = WorkflowNode(kind: .step(stepA))
        let t2 = WorkflowNode(kind: .step(stepB))
        let edgeT1ToT2 = WorkflowEdge(fromNode: t1.id, fromPort: .out, toNode: t2.id)
        var ifGraph = WorkflowGraph(
            nodes: [root, ifNode, t1, t2],
            edges: [
                WorkflowEdge(fromNode: root.id, fromPort: .out, toNode: ifNode.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .trueBranch, toNode: t1.id),
                edgeT1ToT2,
            ]
        )
        let beforeCyclic = ifGraph
        #expect(throws: LuttyError.self) {
            try ifGraph.spliceExistingNode(ifNode.id, ontoEdge: edgeT1ToT2.id, preferredOutputPort: .falseBranch)
        }
        #expect(ifGraph == beforeCyclic)
    }
}
