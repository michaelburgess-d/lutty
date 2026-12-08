import CoreGraphics
import Foundation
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

    // MARK: - 1. WorkflowCanvasGeometry

    @Test func canvasGeometryPortPositionsBezierAndNearestEdgeHitTesting() throws {
        let stepA = try Self.exposureStep(title: "Step A", value: 0.4)
        let stepB = try Self.saturationStep(title: "Step B", value: 0.2)

        let input = WorkflowNode(kind: .input, position: .init(x: 0, y: 0))
        let ifNode = WorkflowNode(
            kind: .ifElse(.predicate(.isRAW(true))),
            position: .init(x: 300, y: 0)
        )
        let switchNode = WorkflowNode(
            kind: .switchRoute([
                WorkflowRouteCase(label: "Portrait", condition: .predicate(.orientation(.equals, .portrait))),
                WorkflowRouteCase(label: "Landscape", condition: .predicate(.orientation(.equals, .landscape))),
            ]),
            position: .init(x: 300, y: 200)
        )
        let nodeA = WorkflowNode(kind: .step(stepA), position: .init(x: 620, y: -60))
        let nodeB = WorkflowNode(kind: .step(stepB), position: .init(x: 620, y: 120))

        // Single-port vs multi-port heights.
        #expect(WorkflowCanvasGeometry.nodeHeight(for: input) == WorkflowCanvasGeometry.nodeBaseHeight)
        #expect(WorkflowCanvasGeometry.nodeHeight(for: nodeA) == WorkflowCanvasGeometry.nodeBaseHeight)
        let ifHeight = WorkflowCanvasGeometry.nodeHeight(for: ifNode)
        let switchHeight = WorkflowCanvasGeometry.nodeHeight(for: switchNode)
        #expect(ifHeight > WorkflowCanvasGeometry.nodeBaseHeight)
        #expect(switchHeight > ifHeight)

        // Input and output port coordinates.
        let inPos = WorkflowCanvasGeometry.inputPortPosition(for: ifNode)
        #expect(inPos == WorkflowPoint(x: 300, y: ifHeight / 2.0))

        let trueOut = WorkflowCanvasGeometry.outputPortPosition(for: ifNode, port: .trueBranch)
        let falseOut = WorkflowCanvasGeometry.outputPortPosition(for: ifNode, port: .falseBranch)
        #expect(trueOut.x == 300 + WorkflowCanvasGeometry.nodeWidth)
        #expect(falseOut.x == 300 + WorkflowCanvasGeometry.nodeWidth)
        #expect(trueOut.y < falseOut.y)
        #expect(abs((falseOut.y - trueOut.y) - WorkflowCanvasGeometry.portRowHeight) < 1e-9)

        let route0Out = WorkflowCanvasGeometry.outputPortPosition(for: switchNode, port: .route(0))
        let route1Out = WorkflowCanvasGeometry.outputPortPosition(for: switchNode, port: .route(1))
        let elseOut = WorkflowCanvasGeometry.outputPortPosition(for: switchNode, port: .elseBranch)
        #expect(route0Out.y < route1Out.y)
        #expect(route1Out.y < elseOut.y)

        // Bezier midpoint & distance on curve vs off curve.
        let p0 = WorkflowCanvasGeometry.outputPortPosition(for: input, port: .out)
        let p3 = WorkflowCanvasGeometry.inputPortPosition(for: ifNode)
        let (c1, c2) = WorkflowCanvasGeometry.cubicControlPoints(from: p0, to: p3)
        #expect(c1.x > p0.x && c1.y == p0.y)
        #expect(c2.x < p3.x && c2.y == p3.y)

        let mid = WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3)
        #expect(abs(mid.x - (p0.x + p3.x) / 2.0) < 1e-9)
        #expect(abs(mid.y - (p0.y + p3.y) / 2.0) < 1e-9)

        let onCurveDist = WorkflowCanvasGeometry.distanceFromPoint(mid, toCubicFrom: p0, c1: c1, c2: c2, to: p3)
        #expect(onCurveDist < 0.01)

        let offCurvePoint = WorkflowPoint(x: mid.x, y: mid.y + 45)
        let offCurveDist = WorkflowCanvasGeometry.distanceFromPoint(offCurvePoint, toCubicFrom: p0, c1: c1, c2: c2, to: p3)
        #expect(offCurveDist > 35 && offCurveDist <= 45.01)

        // Horizontal wire has exact perpendicular distance.
        let hStart = WorkflowPoint(x: 0, y: 100)
        let hEnd = WorkflowPoint(x: 200, y: 100)
        let (hc1, hc2) = WorkflowCanvasGeometry.cubicControlPoints(from: hStart, to: hEnd)
        let hDist = WorkflowCanvasGeometry.distanceFromPoint(
            WorkflowPoint(x: 100, y: 145),
            toCubicFrom: hStart,
            c1: hc1,
            c2: hc2,
            to: hEnd
        )
        #expect(abs(hDist - 45.0) < 0.01)

        let nonFiniteDist = WorkflowCanvasGeometry.distanceFromPoint(.init(x: .nan, y: 0), toCubicFrom: p0, c1: c1, c2: c2, to: p3)
        #expect(nonFiniteDist == .infinity)

        // nearestEdge hit testing and excludingIncidentTo.
        let edgeInToIf = WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: ifNode.id)
        let edgeTrue = WorkflowEdge(fromNode: ifNode.id, fromPort: .trueBranch, toNode: nodeA.id)
        let edgeFalse = WorkflowEdge(fromNode: ifNode.id, fromPort: .falseBranch, toNode: nodeB.id)
        let graph = WorkflowGraph(nodes: [input, ifNode, nodeA, nodeB], edges: [edgeInToIf, edgeTrue, edgeFalse])

        let hit = try #require(WorkflowCanvasGeometry.nearestEdge(to: WorkflowPoint(x: mid.x, y: mid.y + 8), in: graph))
        #expect(hit.edge.id == edgeInToIf.id)
        #expect(hit.distance <= 8.5)

        // Miss when far outside threshold.
        #expect(WorkflowCanvasGeometry.nearestEdge(to: WorkflowPoint(x: mid.x, y: mid.y + 200), in: graph) == nil)

        // Excluding edges incident to `ifNode` skips `edgeInToIf`, `edgeTrue`, and `edgeFalse`.
        #expect(WorkflowCanvasGeometry.nearestEdge(to: mid, in: graph, excludingIncidentTo: ifNode.id) == nil)
        // Excluding `nodeA` still finds `edgeInToIf`.
        let hitNotNodeA = try #require(WorkflowCanvasGeometry.nearestEdge(to: mid, in: graph, excludingIncidentTo: nodeA.id))
        #expect(hitNotNodeA.edge.id == edgeInToIf.id)
    }

    // MARK: - 2. WorkflowCanvasSnapping

    @Test func snappingAlignsToSiblingsEmitsGuidesAndFallsBackToGrid() throws {
        let input = WorkflowNode(kind: .input, position: .init(x: 100, y: 200))
        let sibling = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), position: .init(x: 400, y: 200))
        let dragged = WorkflowNode(kind: .step(try Self.exposureStep()), position: .init(x: 700, y: 400))
        let graph = WorkflowGraph(nodes: [input, sibling, dragged])

        // Align both X to `input.x` (100) and Y to `input.y` (200) within threshold 8.
        let aligned = WorkflowCanvasSnapping.snappedPosition(
            WorkflowPoint(x: 105, y: 196),
            draggingNodeID: dragged.id,
            in: graph
        )
        #expect(aligned.position == WorkflowPoint(x: 100, y: 200))
        #expect(aligned.guides.contains(WorkflowAlignmentGuide(axis: .vertical, coordinate: 100)))
        #expect(aligned.guides.contains(WorkflowAlignmentGuide(axis: .horizontal, coordinate: 200)))

        // Align to vertical center of taller sibling (`ifElse` height 106 -> centerY = 253; dragged height 84 -> y = 211).
        let centerAligned = WorkflowCanvasSnapping.snappedPosition(
            WorkflowPoint(x: 699, y: 213),
            draggingNodeID: dragged.id,
            in: graph
        )
        let expectedCenterY = sibling.position.y + WorkflowCanvasGeometry.nodeHeight(for: sibling) / 2.0
        let expectedTopY = expectedCenterY - WorkflowCanvasGeometry.nodeHeight(for: dragged) / 2.0
        #expect(abs(centerAligned.position.y - expectedTopY) < 1e-9)
        #expect(centerAligned.guides == [WorkflowAlignmentGuide(axis: .horizontal, coordinate: expectedCenterY)])
        // X did not align to any sibling, so it snaps to gridStep = 16 (699 -> 704).
        #expect(centerAligned.position.x == 704)

        // Far from any sibling -> falls back to gridStep on both axes with no guides.
        let gridOnly = WorkflowCanvasSnapping.snappedPosition(
            WorkflowPoint(x: 713, y: 503),
            draggingNodeID: dragged.id,
            in: graph
        )
        #expect(gridOnly.position == WorkflowPoint(x: 720, y: 496))
        #expect(gridOnly.guides.isEmpty)

        // Non-finite proposed coordinates fall back safely to dragged node's position with no guides.
        let safeFallback = WorkflowCanvasSnapping.snappedPosition(
            WorkflowPoint(x: .nan, y: .infinity),
            draggingNodeID: dragged.id,
            in: graph
        )
        #expect(safeFallback.position == dragged.position)
        #expect(safeFallback.guides.isEmpty)
    }

    // MARK: - 3. WorkflowCanvasViewport

    @Test func viewportContentBoundsAndFitTransformClampAndCenter() throws {
        let input = WorkflowNode(kind: .input, position: .init(x: 100, y: 50))
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), position: .init(x: 420, y: 150))
        let smallGraph = WorkflowGraph(nodes: [input, ifNode])

        let bounds = WorkflowCanvasViewport.contentBounds(for: smallGraph, padding: 40)
        #expect(bounds.minX == 60)
        #expect(bounds.minY == 10)
        #expect(bounds.maxX == 420 + WorkflowCanvasGeometry.nodeWidth + 40)
        #expect(bounds.maxY == 150 + WorkflowCanvasGeometry.nodeHeight(for: ifNode) + 40)

        // Medium viewport: zoom inside [minZoom, maxZoom] and content center maps to viewport center.
        let mediumFit = WorkflowCanvasViewport.fitTransform(
            graph: smallGraph,
            viewportWidth: 800,
            viewportHeight: 600,
            padding: 48,
            minZoom: 0.35,
            maxZoom: 1.5
        )
        #expect(mediumFit.zoom >= 0.35 && mediumFit.zoom <= 1.5)
        let tightBounds = WorkflowCanvasViewport.contentBounds(for: smallGraph, padding: 48)
        let centerX = (tightBounds.minX + tightBounds.maxX) / 2.0
        let centerY = (tightBounds.minY + tightBounds.maxY) / 2.0
        let screenCenterX = centerX * mediumFit.zoom + mediumFit.offset.x
        let screenCenterY = centerY * mediumFit.zoom + mediumFit.offset.y
        #expect(abs(screenCenterX - 400) < 1e-9)
        #expect(abs(screenCenterY - 300) < 1e-9)

        // Huge viewport clamps to maxZoom.
        let singleNodeGraph = WorkflowGraph(nodes: [WorkflowNode(kind: .input, position: .zero)])
        let zoomedIn = WorkflowCanvasViewport.fitTransform(
            graph: singleNodeGraph,
            viewportWidth: 2000,
            viewportHeight: 1200,
            minZoom: 0.35,
            maxZoom: 1.5
        )
        #expect(zoomedIn.zoom == 1.5)

        // Very wide graph in a narrow viewport clamps to minZoom.
        let farNode = WorkflowNode(kind: .step(try Self.exposureStep()), position: .init(x: 5000, y: 0))
        let wideGraph = WorkflowGraph(nodes: [input, farNode])
        let zoomedOut = WorkflowCanvasViewport.fitTransform(
            graph: wideGraph,
            viewportWidth: 600,
            viewportHeight: 400,
            minZoom: 0.35,
            maxZoom: 1.5
        )
        #expect(zoomedOut.zoom == 0.35)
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

    // MARK: - 5. WorkflowGraph.listTreeProjection()

    @Test func listTreeProjectionHandlesLinearIfElseMergeSwitchAndDisconnectedNodes() throws {
        let stepA = try Self.exposureStep(title: "Step A", value: 0.2)
        let stepB = try Self.saturationStep(title: "Step B", value: 0.3)

        // Linear chain.
        let linear = WorkflowGraph.fromLinear(steps: [stepA, stepB])
        let linearItems = linear.listTreeProjection()
        #expect(linearItems.count == 2)
        #expect(linearItems.map(\.node.displayTitle) == ["Step A", "Step B"])
        #expect(linearItems.allSatisfy { $0.depth == 0 && $0.branchBadge == nil && !$0.isMergeReference })

        // Diamond If/Else -> Merge -> Shared + disconnected orphan.
        let input = WorkflowNode(kind: .input)
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), title: "RAW?")
        let trueStep = WorkflowNode(kind: .step(stepA), title: "Develop RAW")
        let falseStep = WorkflowNode(kind: .step(stepB), title: "Web Pop")
        let mergeNode = WorkflowNode(kind: .merge, title: "Join")
        let sharedExport = WorkflowNode(kind: .exportPreset(.init(presetID: "jpeg-web", kind: .photo)), title: "Export")
        let orphan = WorkflowNode(kind: .filter(.predicate(.hasGPS(true))), title: "Orphan Filter", position: .init(x: 900, y: 400))

        let diamond = WorkflowGraph(
            nodes: [input, ifNode, falseStep, trueStep, mergeNode, sharedExport, orphan],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: ifNode.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .falseBranch, toNode: falseStep.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .trueBranch, toNode: trueStep.id),
                WorkflowEdge(fromNode: trueStep.id, fromPort: .out, toNode: mergeNode.id),
                WorkflowEdge(fromNode: falseStep.id, fromPort: .out, toNode: mergeNode.id),
                WorkflowEdge(fromNode: mergeNode.id, fromPort: .out, toNode: sharedExport.id),
            ]
        )

        let diamondItems = diamond.listTreeProjection()
        // Unique row IDs even though `mergeNode` appears twice (primary + merge reference).
        #expect(Set(diamondItems.map(\.id)).count == diamondItems.count)
        // Expected order: If (0), True: Develop RAW (1), Merge: Join (1, ref:false), Export (1), False: Web Pop (1), Merge: Join (1, ref:true), Unconnected: Orphan (0).
        #expect(diamondItems.map(\.nodeID) == [
            ifNode.id, trueStep.id, mergeNode.id, sharedExport.id, falseStep.id, mergeNode.id, orphan.id,
        ])
        #expect(diamondItems[0].depth == 0 && diamondItems[0].branchBadge == nil)
        #expect(diamondItems[1].depth == 1 && diamondItems[1].branchBadge == "True" && diamondItems[1].branchPort == .trueBranch)
        #expect(diamondItems[2].nodeID == mergeNode.id && !diamondItems[2].isMergeReference && diamondItems[2].branchBadge == "Merge")
        #expect(diamondItems[3].nodeID == sharedExport.id && diamondItems[3].depth == 1)
        #expect(diamondItems[4].depth == 1 && diamondItems[4].branchBadge == "False" && diamondItems[4].branchPort == .falseBranch)
        #expect(diamondItems[5].nodeID == mergeNode.id && diamondItems[5].isMergeReference && diamondItems[5].branchBadge == "Merge")
        #expect(diamondItems[6].nodeID == orphan.id && diamondItems[6].depth == 0 && diamondItems[6].branchBadge == "Unconnected")
        // Downstream sharedExport appears only once (not duplicated under the second merge visit).
        #expect(diamondItems.count(where: { $0.nodeID == sharedExport.id }) == 1)

        // Switch cases in deterministic route(0), route(1), else order.
        let swInput = WorkflowNode(kind: .input)
        let swNode = WorkflowNode(
            kind: .switchRoute([
                WorkflowRouteCase(label: "Vertical", condition: .predicate(.orientation(.equals, .portrait))),
                WorkflowRouteCase(label: "Horizontal", condition: .predicate(.orientation(.equals, .landscape))),
            ]),
            title: "Orientation"
        )
        let n0 = WorkflowNode(kind: .exportPreset(.init(presetID: "reel", kind: .video)), title: "Reel")
        let n1 = WorkflowNode(kind: .exportPreset(.init(presetID: "yt", kind: .video)), title: "YouTube")
        let nElse = WorkflowNode(kind: .exportPreset(.init(presetID: "square", kind: .any)), title: "Square")
        let switchGraph = WorkflowGraph(
            nodes: [swInput, swNode, nElse, n1, n0],
            edges: [
                WorkflowEdge(fromNode: swInput.id, fromPort: .out, toNode: swNode.id),
                WorkflowEdge(fromNode: swNode.id, fromPort: .elseBranch, toNode: nElse.id),
                WorkflowEdge(fromNode: swNode.id, fromPort: .route(1), toNode: n1.id),
                WorkflowEdge(fromNode: swNode.id, fromPort: .route(0), toNode: n0.id),
            ]
        )
        let switchItems = switchGraph.listTreeProjection()
        #expect(switchItems.map(\.nodeID) == [swNode.id, n0.id, n1.id, nElse.id])
        #expect(switchItems[1].branchBadge == "Vertical" && switchItems[1].branchPort == .route(0) && switchItems[1].depth == 1)
        #expect(switchItems[2].branchBadge == "Horizontal" && switchItems[2].branchPort == .route(1) && switchItems[2].depth == 1)
        #expect(switchItems[3].branchBadge == "Else" && switchItems[3].branchPort == .elseBranch && switchItems[3].depth == 1)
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

    // MARK: - 7. WorkflowNode Parameter Summary & Preflight Status

    @Test func nodeParameterSummaryAndPreflightStatus() throws {
        let styleStep = try Self.styleStep(stock: .warm, strength: 0.75)
        let styleNode = WorkflowNode(kind: .step(styleStep))
        #expect(styleNode.parameterSummary() == "Style: Warm · 75%")
        #expect(styleNode.preflightStatus == .onDevice)

        // Auto Frame summary.
        let autoFrameStep = try AutomationStep.autoFrameStep(aspect: .vertical, mode: "auto")
        let autoFrameNode = WorkflowNode(kind: .step(autoFrameStep))
        #expect(autoFrameNode.parameterSummary() == "Crop: 9:16 Auto Frame")
        #expect(autoFrameNode.preflightStatus == .onDevice)

        // Enhance summary.
        let enhanceStep = try AutomationStep.enhanceStep(steps: [.tone, .audio])
        let enhanceNode = WorkflowNode(kind: .step(enhanceStep))
        #expect(enhanceNode.parameterSummary() == "Enhance: Tone & Exposure, Loudness")

        // Bypassed node reports `.bypassed` regardless of underlying step.
        var disabledNode = styleNode
        disabledNode.enabled = false
        #expect(disabledNode.preflightStatus == .bypassed)
        #expect(WorkflowNodePreflight.bypassed.displayTitle == "Bypassed")

        // Video-only step, Unify, Audio Match, Composite, and video-only export report `.requiresVideo`.
        let videoStep = try Self.videoTimelineStep()
        #expect(WorkflowNode(kind: .step(videoStep)).preflightStatus == .requiresVideo)
        #expect(WorkflowNode(kind: .unify).preflightStatus == .requiresVideo)
        #expect(WorkflowNode(kind: .audioMatch).preflightStatus == .requiresVideo)
        #expect(WorkflowNode(kind: .composite).preflightStatus == .requiresVideo)
        let videoExport = WorkflowNode(kind: .exportPreset(.init(presetID: "youtube-4k", kind: .video, aspect: "keep")))
        #expect(videoExport.preflightStatus == .requiresVideo)
        #expect(videoExport.parameterSummary() == "youtube-4k · Videos · Keep Aspect")

        let photoExport = WorkflowNode(kind: .exportPreset(.init(presetID: "high-def-image", kind: .photo)))
        #expect(photoExport.preflightStatus == .onDevice)

        // Click smart mask produces warning.
        var clickGrade = Grade()
        var clickLayer = StyleLayerDecision(name: "Subject", styleKey: StockLook.warm.rawValue)
        clickLayer.mask = .smart
        clickLayer.smartMask = SmartMaskConfig(
            kind: .click,
            prompts: [SmartMaskPrompt(kind: .point(x: 0.5, y: 0.5, positive: true))]
        )
        clickGrade.styleLayers = [clickLayer]
        let clickStep = try #require(try AutomationStep.capture(before: Grade(), after: clickGrade, title: "Click Mask"))
        if case .warning(let msg) = WorkflowNode(kind: .step(clickStep)).preflightStatus {
            #expect(msg.lowercased().contains("click mask"))
        } else {
            Issue.record("Expected warning preflight status for click smart mask step.")
        }

        // Point focus depth produces warning.
        var depthGrade = Grade()
        depthGrade.picture.depth = DepthAdjustments(
            blur: LensBlurSettings(amount: 0.5, focus: 0.4, focusMode: .point, focusPoint: CGPoint(x: 0.5, y: 0.5))
        )
        let depthStep = try #require(try AutomationStep.capture(before: Grade(), after: depthGrade, title: "Point Depth"))
        if case .warning(let msg) = WorkflowNode(kind: .step(depthStep)).preflightStatus {
            #expect(msg.lowercased().contains("depth focus point"))
        } else {
            Issue.record("Expected warning preflight status for point focus depth step.")
        }

        // Condition & Switch summaries.
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        #expect(!ifNode.parameterSummary().isEmpty)
        let switchNode = WorkflowNode(kind: .switchRoute([
            WorkflowRouteCase(label: "Photos", condition: .predicate(.mediaKind(.equals, .photo))),
            WorkflowRouteCase(label: "Reels", condition: .predicate(.orientation(.equals, .portrait))),
        ]))
        #expect(switchNode.parameterSummary() == "Photos · Reels · Else")
    }

    // MARK: - 8. AutomationWorkflow Helpers & Validation Invariant

    @Test func automationWorkflowSetGraphActionableCountAndRunsOnFiles() throws {
        let stepA = try Self.exposureStep(title: "A", value: 0.25)
        let stepB = try Self.saturationStep(title: "B", value: 0.35)

        // Plain linear workflow (no graph).
        var workflow = AutomationWorkflow(name: "Test Workflow", steps: [stepA])
        #expect(workflow.actionableCount == 1)
        #expect(workflow.runsOnFiles)

        // Unify-only workflow (no graph) does not run on files.
        let unifyOnly = AutomationWorkflow(
            name: "Unify Only",
            unify: [AutomationUnifyStep(title: "Style", change: .style(.noir))]
        )
        #expect(unifyOnly.actionableCount == 1)
        #expect(!unifyOnly.runsOnFiles)

        // setGraph with linear graph keeps `steps == linear` and validates cleanly.
        let linearGraph = WorkflowGraph.fromLinear(steps: [stepA, stepB])
        workflow.setGraph(linearGraph)
        try workflow.validate()
        #expect(workflow.graph == linearGraph)
        #expect(workflow.steps == [stepA, stepB])
        #expect(workflow.actionableCount == 2)
        #expect(workflow.runsOnFiles)

        // setGraph with branching graph clears `steps` to `[]` so validate() invariant holds.
        let input = WorkflowNode(kind: .input)
        let branch = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let stepNode = WorkflowNode(kind: .step(stepA))
        let exportNode = WorkflowNode(kind: .exportPreset(.init(presetID: "whatsapp", kind: .photo)))
        let branchingGraph = WorkflowGraph(
            nodes: [input, branch, stepNode, exportNode],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: stepNode.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: exportNode.id),
            ]
        )
        workflow.setGraph(branchingGraph)
        try workflow.validate()
        #expect(workflow.steps.isEmpty)
        #expect(workflow.actionableCount == 3) // branch + stepNode + exportNode
        #expect(workflow.runsOnFiles)

        // Graph with only `.unify` node reports `runsOnFiles == false`.
        let unifyInput = WorkflowNode(kind: .input)
        let unifyNode = WorkflowNode(kind: .unify)
        let unifyGraph = WorkflowGraph(
            nodes: [unifyInput, unifyNode],
            edges: [WorkflowEdge(fromNode: unifyInput.id, fromPort: .out, toNode: unifyNode.id)]
        )
        let unifyGraphWorkflow = AutomationWorkflow(name: "Graph Unify Only", graph: unifyGraph)
        #expect(!unifyGraphWorkflow.runsOnFiles)
        #expect(unifyGraphWorkflow.actionableCount == 1)

        // setGraph(nil) clears graph.
        workflow.setGraph(nil)
        #expect(workflow.graph == nil)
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

    @Test func listTreeProjectionHandlesDuplicateIDsDisconnectedCyclesAndStarterTemplate2() throws {
        // 1. Unvalidated graph with duplicate node IDs must not crash (uniquingKeysWith).
        let sharedID = UUID()
        let dupInput = WorkflowNode(kind: .input)
        let dupA = WorkflowNode(id: sharedID, kind: .merge, title: "First")
        let dupB = WorkflowNode(id: sharedID, kind: .merge, title: "Second")
        let dupGraph = WorkflowGraph(
            nodes: [dupInput, dupA, dupB],
            edges: [WorkflowEdge(fromNode: dupInput.id, fromPort: .out, toNode: sharedID)]
        )
        let dupProjection = dupGraph.listTreeProjection()
        #expect(dupProjection.count == 1)
        #expect(dupProjection[0].node.displayTitle == "First")

        // 2. Unvalidated disconnected cycle terminates deterministically under "Unconnected".
        let cycInput = WorkflowNode(kind: .input)
        let cyc1 = WorkflowNode(kind: .merge, title: "C1", position: .init(x: 100, y: 0))
        let cyc2 = WorkflowNode(kind: .merge, title: "C2", position: .init(x: 200, y: 0))
        let cycGraph = WorkflowGraph(
            nodes: [cycInput, cyc1, cyc2],
            edges: [
                WorkflowEdge(fromNode: cyc1.id, fromPort: .out, toNode: cyc2.id),
                WorkflowEdge(fromNode: cyc2.id, fromPort: .out, toNode: cyc1.id),
            ]
        )
        let cycProjection = cycGraph.listTreeProjection()
        #expect(cycProjection.contains { $0.nodeID == cyc1.id && $0.branchBadge == "Unconnected" })
        #expect(cycProjection.contains { $0.nodeID == cyc2.id })
        #expect(Set(cycProjection.map(\.id)).count == cycProjection.count)

        // 3. Starter Template #2 (RAW Archival Master + JPEG Web: If.false -> Merge directly).
        let templates = WorkflowGraph.starterTemplates()
        let template2 = try #require(templates.count >= 2 ? templates[1] : nil)
        let t2Items = template2.effectiveGraph.listTreeProjection()
        #expect(Set(t2Items.map(\.id)).count == t2Items.count)
        let mergeRows = t2Items.filter { if case .merge = $0.node.kind { return true }; return false }
        #expect(mergeRows.count == 2)
        #expect(mergeRows.count(where: { !$0.isMergeReference }) == 1)
        #expect(mergeRows.count(where: { $0.isMergeReference && $0.branchBadge == "False" && $0.branchPort == .falseBranch }) == 1)
    }

    @Test func nodeParameterSummaryCoversAllStepAndNodeKinds() throws {
        // Picture adjustments: 1, 2, and 3+ adjustments.
        let onePic = try Self.exposureStep(title: "Exp", value: 0.5)
        #expect(WorkflowNode(kind: .step(onePic)).parameterSummary() == "Exposure +0.50")

        var twoPicGrade = Grade()
        twoPicGrade.picture.exposure = 0.2
        twoPicGrade.picture.contrast = 0.3
        let twoPicStep = try #require(try AutomationStep.capture(before: Grade(), after: twoPicGrade, title: "Two Pic"))
        #expect(WorkflowNode(kind: .step(twoPicStep)).parameterSummary() == "Contrast, Exposure")

        var threePicGrade = Grade()
        threePicGrade.picture.exposure = 0.2
        threePicGrade.picture.contrast = 0.3
        threePicGrade.picture.warmth = 0.1
        let threePicStep = try #require(try AutomationStep.capture(before: Grade(), after: threePicGrade, title: "Three Pic"))
        #expect(WorkflowNode(kind: .step(threePicStep)).parameterSummary() == "3 picture adjustments")

        // Text overlay.
        var textGrade = Grade()
        var overlay = TextOverlay()
        overlay.content = "Kyoto 2026"
        textGrade.textOverlays = [overlay]
        let textStep = try #require(try AutomationStep.capture(before: Grade(), after: textGrade, title: "Text"))
        #expect(WorkflowNode(kind: .step(textStep)).parameterSummary() == "Text: Kyoto 2026")

        // Depth effects.
        var depthGrade = Grade()
        depthGrade.picture.depth = DepthAdjustments(blur: LensBlurSettings(amount: 0.4, focus: 0.5))
        let depthStep = try #require(try AutomationStep.capture(before: Grade(), after: depthGrade, title: "Depth"))
        #expect(WorkflowNode(kind: .step(depthStep)).parameterSummary() == "Depth Effects")

        // Audio edits.
        var audioGrade = Grade()
        audioGrade.audio.gainDB = 3.0
        let audioStep = try #require(try AutomationStep.capture(before: Grade(), after: audioGrade, title: "Audio"))
        #expect(WorkflowNode(kind: .step(audioStep)).parameterSummary() == "Audio")

        // Timeline.
        let timelineStep = try Self.videoTimelineStep(title: "Split")
        #expect(WorkflowNode(kind: .step(timelineStep)).parameterSummary() == "Timeline")

        // Retouch.
        var retouchGrade = Grade()
        let spot = try RetouchSpot(center: .init(x: 0.5, y: 0.5), radius: 0.03, sourceOffset: .init(x: 0.1, y: 0.1))
        retouchGrade.retouchOperations = [.spot(spot)]
        let retouchStep = try #require(try AutomationStep.capture(before: Grade(), after: retouchGrade, title: "Retouch"))
        #expect(WorkflowNode(kind: .step(retouchStep)).parameterSummary() == "Retouch")

        // Control & set nodes.
        #expect(WorkflowNode(kind: .filter(.predicate(.isRAW(true)))).parameterSummary() == "Keep if Is RAW")
        #expect(WorkflowNode(kind: .merge).parameterSummary() == "Combine branches")
        #expect(WorkflowNode(kind: .audioMatch).parameterSummary() == "Match audio loudness & tone")
        #expect(WorkflowNode(kind: .unify).parameterSummary() == "Assemble Unify reel")
        #expect(WorkflowNode(kind: .composite).parameterSummary() == "Apply Composite scenes")
    }

    @Test func conditionMaxSubtreeDepthCanWrapInNotAndParseTokenList() throws {
        let leaf: WorkflowCondition = .predicate(.isRAW(true))
        let pair: WorkflowCondition = .all([leaf, .predicate(.hasAudio(true))])
        let nestedNot: WorkflowCondition = .not(pair)

        #expect(leaf.maxSubtreeDepth == 1)
        #expect(pair.maxSubtreeDepth == 2)
        #expect(nestedNot.maxSubtreeDepth == 3)

        // Depths 14–16 boundary checks against maxDepth == 16.
        #expect(leaf.canWrapInNot(atDepth: 14))
        #expect(leaf.canWrapInNot(atDepth: 15))
        #expect(!leaf.canWrapInNot(atDepth: 16))

        #expect(pair.canWrapInNot(atDepth: 14))
        #expect(!pair.canWrapInNot(atDepth: 15))
        #expect(!pair.canWrapInNot(atDepth: 16))

        #expect(!nestedNot.canWrapInNot(atDepth: 14))

        // WorkflowPredicate.parseTokenList: trailing commas, leading dots, semicolons/newlines, dedupe, 64-item cap.
        let extParsed = WorkflowPredicate.parseTokenList(" .ARW, dng; .mp4\n, arw,  , ..mov ", normalizeExtensions: true)
        #expect(extParsed == ["arw", "dng", "mp4", "mov"])

        let codecParsed = WorkflowPredicate.parseTokenList("HEVC, h264; hevc\nProRes, ", normalizeExtensions: false)
        #expect(codecParsed == ["HEVC", "h264", "ProRes"])

        let overCapRaw = (1...80).map { "ext\($0)" }.joined(separator: ", ")
        let capped = WorkflowPredicate.parseTokenList(overCapRaw, normalizeExtensions: true)
        #expect(capped.count == 64)
        #expect(capped.first == "ext1" && capped.last == "ext64")
    }

    // MARK: - 10. Dry-Run Stale Invalidation & Inspector Masthead (`UX-240`, `UX-242`)

    @Test func dryRunStateTracksPartialScanAndStaleCountInvalidation() throws {
        let stepA = try Self.exposureStep(title: "Denoise", value: 0.3)
        let input = WorkflowNode(kind: .input)
        let branch = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), title: "RAW?")
        let stepNode = WorkflowNode(kind: .step(stepA))
        let originalGraph = WorkflowGraph(
            nodes: [input, branch, stepNode],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: stepNode.id),
            ]
        )
        let workflow = AutomationWorkflow(name: "Stale Check", graph: originalGraph)
        let rawItem = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/a.arw"))
        let jpgItem = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/b.jpg"))

        let partialReport = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: [rawItem])
        let fullReport = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: [rawItem, jpgItem])

        var state = WorkflowDryRunState()
        #expect(!state.isRunning && !state.isStale && state.partialScanNotice == nil)

        state.begin(workflowID: workflow.id, graph: originalGraph, targetCount: 2)
        #expect(state.isRunning)
        #expect(!state.isStale)
        #expect(state.partialScanNotice == "Reading 2 files… counts are partial")

        state.updateProgress(workflowID: workflow.id, report: partialReport)
        #expect(state.isRunning)
        #expect(state.processedCount == 1)
        #expect(state.report == partialReport)

        state.finish(workflowID: workflow.id, report: fullReport)
        #expect(!state.isRunning)
        #expect(!state.isStale)
        #expect(state.processedCount == 2)
        #expect(state.partialScanNotice == nil)
        #expect(state.report == fullReport)

        // Mutating the graph marks existing counts stale while keeping them visible for "Preview again".
        var mutatedGraph = originalGraph
        try mutatedGraph.setEnabled(false, forNode: stepNode.id)
        state.invalidateIfGraphChanged(workflowID: workflow.id, updatedGraph: mutatedGraph)
        #expect(state.isStale)
        #expect(state.report == fullReport)

        // Undoing back to the evaluated graph restores fresh state.
        state.invalidateIfGraphChanged(workflowID: workflow.id, updatedGraph: originalGraph)
        #expect(!state.isStale)

        // Different workflow ID does not affect this workflow's state.
        state.invalidateIfGraphChanged(workflowID: UUID(), updatedGraph: mutatedGraph)
        #expect(!state.isStale)

        // Clear resets all fields.
        state.clear()
        #expect(state.report == nil && !state.isStale && !state.isRunning && state.workflowID == nil)
    }

    @Test func nodeInspectorMastheadAndKindNoun() throws {
        let styleStep = try Self.styleStep(title: "Style · Warm")
        #expect(WorkflowNode(kind: .step(styleStep)).inspectorMastheadTitle == "Step: Style · Warm")
        #expect(WorkflowNode(kind: .ifElse(.predicate(.isRAW(true)))).inspectorMastheadTitle == "Branch: If / Else")
        #expect(WorkflowNode(kind: .filter(.predicate(.isRAW(true))), title: "RAW Only").inspectorMastheadTitle == "Filter: RAW Only")
        #expect(WorkflowNode(kind: .merge).inspectorMastheadTitle == "Merge: Merge")
        #expect(WorkflowNode(kind: .input).inspectorMastheadTitle == "Input Media")
        #expect(WorkflowNode(kind: .step(styleStep)).kindNoun == "Step")
        #expect(WorkflowNode(kind: .ifElse(.predicate(.isRAW(true)))).kindNoun == "Branch")
    }
}
