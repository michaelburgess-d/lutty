import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkflowNodeCanvasTests {
    // MARK: - Undo

    @Test func undoStackSupportsUndoRedoCoalescingAndBoundedCapacity() throws {
        let graphs = try (0..<5).map { index in
            WorkflowGraph.fromLinear(steps: [try recordedStep("S\(index)") { $0.picture.exposure = Double(index + 1) / 10 }])
        }
        var stack = WorkflowGraphUndoStack(maxEntries: 3)
        #expect(!stack.canUndo && !stack.canRedo)
        let nothing = (stack.undo(current: graphs[0]), stack.redo(current: graphs[0]))
        #expect(nothing.0 == nil && nothing.1 == nil)

        stack.record(before: graphs[0], label: "Add S1")
        #expect(stack.undoCount == 1 && stack.undoLabel == "Add S1" && !stack.canRedo)
        let undone = stack.undo(current: graphs[1])
        #expect(undone == graphs[0])
        #expect(!stack.canUndo && stack.redoCount == 1 && stack.redoLabel == "Add S1")
        let redone = stack.redo(current: graphs[0])
        #expect(redone == graphs[1])
        #expect(stack.canUndo && !stack.canRedo)

        // A new edit clears what could be redone.
        _ = stack.undo(current: graphs[1])
        #expect(stack.canRedo)
        stack.record(before: graphs[0], label: "Branch Edit")
        #expect(!stack.canRedo && stack.redoCount == 0)

        // Changes under one key, such as a drag, are one step back to where it began.
        stack.clear()
        for index in 0..<3 { stack.record(before: graphs[index], label: "Edit Condition (\(index))", coalesceKey: "cond-1") }
        #expect(stack.undoCount == 1 && stack.undoLabel == "Edit Condition (2)")
        let beforeTheDrag = stack.undo(current: graphs[3])
        #expect(beforeTheDrag == graphs[0])

        // Another key, or none, is a step of its own. The oldest step goes when there are too many.
        stack.clear()
        for (index, key) in ["k1", "k2", nil, nil].enumerated() {
            stack.record(before: graphs[index], label: "E\(index)", coalesceKey: key)
        }
        #expect(stack.undoCount == 3)
        var steps: [WorkflowGraph] = []
        while let previous = stack.undo(current: graphs[4]) { steps.append(previous) }
        #expect(steps == [graphs[3], graphs[2], graphs[1]])

        // Undo restores the reel and sound steps beside the graph too.
        let step = try recordedStep("Exposure") { $0.picture.exposure = 0.25 }
        let reel = AutomationUnifyStep(title: "Reel", change: .style(.noir))
        let match = AutomationAudioMatchStep(title: "Match", mode: .levels, entries: [.init(
            target: .init(sourcePath: "/tmp/a.mov", relativePath: "a.mov", fileName: "a.mov"), clipClass: .ambience,
            disposition: .matched, isReference: false, before: AudioEdits(), after: AudioEdits())])
        let full = WorkflowDraftSnapshot(graph: .fromLinear(steps: [step], unify: [reel], audioMatch: [match]),
                                         unify: [reel], audioMatch: [match], composite: [])
        let emptied = WorkflowDraftSnapshot(graph: .fromLinear(steps: [step]), unify: [], audioMatch: [], composite: [])
        var drafts = WorkflowGraphUndoStack()
        drafts.record(before: full, label: "Delete Set Nodes")
        let restored = drafts.undo(current: emptied)
        #expect(restored == full)
        #expect(restored?.audioMatch == [match] && restored?.unify == [reel])
        let deletedAgain = drafts.redo(current: full)
        #expect(deletedAgain == emptied)
    }

    // MARK: - Dragging a step onto a wire

    @Test func spliceExistingNodeRelocatesHealsAndRejectsInvalidOrCyclicSplices() throws {
        let input = WorkflowNode(kind: .input)
        let a = try WorkflowNode.step("A") { $0.picture.exposure = 0.2 }
        let b = try WorkflowNode.step("B") { $0.picture.saturation = 0.3 }
        let c = try WorkflowNode.step("C") { $0.picture.contrast = 0.5 }
        func wire(from: WorkflowNode, to: WorkflowNode, in graph: WorkflowGraph) throws -> UUID {
            try #require(graph.edges.first { $0.fromNode == from.id && $0.toNode == to.id }).id
        }

        // B moves in front of A, then back behind it. The others stay connected.
        var graph = WorkflowGraph.chain(input, a, b, c)
        try graph.spliceExistingNode(b.id, ontoEdge: wire(from: input, to: a, in: graph))
        try graph.validate()
        #expect(graph.linearEquivalence()?.map(\.title) == ["B", "A", "C"])
        try graph.spliceExistingNode(b.id, ontoEdge: wire(from: a, to: c, in: graph))
        try graph.validate()
        #expect(graph.linearEquivalence()?.map(\.title) == ["A", "B", "C"])

        // A step can't go on its own wire, the input can't move, and both must exist. Nothing changes.
        let before = graph
        let own = try wire(from: a, to: b, in: graph)
        for (node, edge) in [(b.id, own), (input.id, own), (UUID(), own), (b.id, UUID())] {
            #expect(throws: LuttyError.self) { try graph.spliceExistingNode(node, ontoEdge: edge) }
        }
        #expect(graph == before)

        // A merge moved past the next merge hands both its wires to it.
        let branch = WorkflowNode.ifElse(.isRAW(true)), export = WorkflowNode.export("whatsapp")
        let first = WorkflowNode(kind: .merge, title: "M1"), second = WorkflowNode(kind: .merge, title: "M2")
        let toExport = WorkflowEdge(second, to: export)
        var merging = WorkflowGraph(nodes: [input, branch, a, b, first, second, export], edges: [
            WorkflowEdge(input, to: branch), WorkflowEdge(branch, .trueBranch, to: a), WorkflowEdge(branch, .falseBranch, to: b),
            WorkflowEdge(a, to: first), WorkflowEdge(b, to: first), WorkflowEdge(first, to: second), toExport,
        ])
        try merging.validate()
        try merging.spliceExistingNode(first.id, ontoEdge: toExport.id)
        try merging.validate()
        #expect(merging.edges.count { $0.toNode == second.id } == 2)
        #expect(merging.destination(of: second, .out) == first.id)
        #expect(merging.destination(of: first, .out) == export.id)

        // An If moved below its own branch would loop, on either side.
        let below = WorkflowEdge(b, to: c)
        for (side, other) in [(WorkflowPort.trueBranch, WorkflowPort.falseBranch), (.falseBranch, .trueBranch)] {
            var looping = WorkflowGraph(nodes: [input, branch, a, b, c], edges: [
                WorkflowEdge(input, to: branch), WorkflowEdge(branch, side, to: a), WorkflowEdge(branch, other, to: b), below,
            ])
            try looping.validate()
            let unchanged = looping
            let error = #expect(throws: LuttyError.self) {
                try looping.spliceExistingNode(branch.id, ontoEdge: below.id, preferredOutputPort: side)
            }
            #expect(error?.localizedDescription == "Workflow graphs cannot contain cycles.")
            #expect(looping == unchanged)
        }
    }

    // MARK: - Editing switch cases

    @Test func updateSwitchCasesRemapsAndDeletesEdgesByCaseIDPreservingElse() throws {
        let photo = WorkflowRouteCase(label: "Photo", condition: .predicate(.mediaKind(.equals, .photo)))
        let portrait = WorkflowRouteCase(label: "Portrait", condition: .predicate(.orientation(.equals, .portrait)))
        let noisy = WorkflowRouteCase(label: "High ISO", condition: .predicate(.iso(.gte(3200))))
        let input = WorkflowNode(kind: .input)
        let route = WorkflowNode(kind: .switchRoute([photo, portrait, noisy]), title: "Router")
        let toPhoto = WorkflowNode.export("whatsapp"), toPortrait = WorkflowNode.export("instagram-reel", .video)
        let toNoisy = WorkflowNode.export("high-def-image"), toElse = WorkflowNode.export("youtube-4k", .any)
        var graph = WorkflowGraph(nodes: [input, route, toPhoto, toPortrait, toNoisy, toElse], edges: [
            WorkflowEdge(input, to: route), WorkflowEdge(route, .route(0), to: toPhoto),
            WorkflowEdge(route, .route(1), to: toPortrait), WorkflowEdge(route, .route(2), to: toNoisy),
            WorkflowEdge(route, .elseBranch, to: toElse),
        ])
        try graph.validate()

        // Each case keeps its own export when the cases move or one is deleted.
        let edits: [(name: String, cases: [WorkflowRouteCase], exports: [WorkflowNode])] = [
            ("Portrait moved up", [portrait, photo, noisy], [toPortrait, toPhoto, toNoisy]),
            ("moved back", [photo, portrait, noisy], [toPhoto, toPortrait, toNoisy]),
            ("Photo deleted", [portrait, noisy], [toPortrait, toNoisy]),
        ]
        for edit in edits {
            try graph.updateSwitchCases(nodeID: route.id, cases: edit.cases)
            #expect((0..<3).compactMap { graph.destination(of: route, .route($0)) } == edit.exports.map(\.id), "\(edit.name)")
            #expect(graph.destination(of: route, .elseBranch) == toElse.id, "\(edit.name)")
        }
        #expect(!graph.edges.contains { $0.toNode == toPhoto.id })

        // No cases, or the same one twice, changes nothing.
        let before = graph
        #expect(throws: LuttyError.self) { try graph.updateSwitchCases(nodeID: route.id, cases: []) }
        #expect(throws: LuttyError.self) { try graph.updateSwitchCases(nodeID: route.id, cases: [portrait, portrait]) }
        #expect(graph == before)
    }
}
