import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

// MARK: - Canvas Geometry & Hit Testing

/// Pure deterministic geometry, Bezier wire math, and hit-testing helpers for the visual workflow graph canvas.
public enum WorkflowCanvasGeometry: Sendable {
    public static let nodeWidth: Double = 224.0
    public static let nodeBaseHeight: Double = 84.0
    public static let portRowHeight: Double = 22.0
    public static let portRadius: Double = 6.0
    public static let snapGridStep: Double = 16.0
    public static let alignThreshold: Double = 8.0
    public static let wireInsertThreshold: Double = 28.0

    public static func nodeHeight(for node: WorkflowNode) -> Double {
        let outgoingCount = max(1, node.allowedOutgoingPorts.count)
        guard outgoingCount > 1 else { return nodeBaseHeight }
        return nodeBaseHeight + Double(outgoingCount - 1) * portRowHeight
    }

    public static func inputPortPosition(for node: WorkflowNode) -> WorkflowPoint {
        WorkflowPoint(x: node.position.x, y: node.position.y + nodeHeight(for: node) / 2.0)
    }

    public static func outputPortPosition(for node: WorkflowNode, port: WorkflowPort) -> WorkflowPoint {
        let ports = node.allowedOutgoingPorts
        let height = nodeHeight(for: node)
        let x = node.position.x + nodeWidth
        guard ports.count > 1 else {
            return WorkflowPoint(x: x, y: node.position.y + height / 2.0)
        }
        let index = ports.firstIndex(of: port) ?? 0
        let span = Double(ports.count - 1) * portRowHeight
        let centerY = node.position.y + height / 2.0
        let y = centerY - span / 2.0 + Double(index) * portRowHeight
        return WorkflowPoint(x: x, y: y)
    }

    public static func cubicControlPoints(
        from start: WorkflowPoint,
        to end: WorkflowPoint
    ) -> (c1: WorkflowPoint, c2: WorkflowPoint) {
        let dx = end.x - start.x
        let handle = dx >= 0
            ? max(40.0, dx * 0.5)
            : max(64.0, abs(dx) * 0.5)
        return (
            c1: WorkflowPoint(x: start.x + handle, y: start.y),
            c2: WorkflowPoint(x: end.x - handle, y: end.y)
        )
    }

    public static func pointOnCubic(
        from p0: WorkflowPoint,
        c1: WorkflowPoint,
        c2: WorkflowPoint,
        to p3: WorkflowPoint,
        t: Double
    ) -> WorkflowPoint {
        let u = 1.0 - t
        let uu = u * u
        let tt = t * t
        let uuu = uu * u
        let ttt = tt * t
        let x = uuu * p0.x + 3.0 * uu * t * c1.x + 3.0 * u * tt * c2.x + ttt * p3.x
        let y = uuu * p0.y + 3.0 * uu * t * c1.y + 3.0 * u * tt * c2.y + ttt * p3.y
        return WorkflowPoint(x: x, y: y)
    }

    public static func bezierMidpoint(from p0: WorkflowPoint, to p3: WorkflowPoint) -> WorkflowPoint {
        let (c1, c2) = cubicControlPoints(from: p0, to: p3)
        return pointOnCubic(from: p0, c1: c1, c2: c2, to: p3, t: 0.5)
    }

    public static func distanceFromPoint(
        _ point: WorkflowPoint,
        toCubicFrom p0: WorkflowPoint,
        c1: WorkflowPoint,
        c2: WorkflowPoint,
        to p3: WorkflowPoint,
        samples: Int = 24
    ) -> Double {
        guard point.isFinite, p0.isFinite, c1.isFinite, c2.isFinite, p3.isFinite else {
            return .infinity
        }
        let segmentCount = max(1, samples)
        var bestSquared = Double.infinity
        var previous = p0
        for step in 1...segmentCount {
            let t = Double(step) / Double(segmentCount)
            let current = pointOnCubic(from: p0, c1: c1, c2: c2, to: p3, t: t)
            let distSq = squaredDistanceFromPoint(point, toSegmentFrom: previous, to: current)
            if distSq < bestSquared {
                bestSquared = distSq
            }
            previous = current
        }
        return bestSquared.squareRoot()
    }

    public static func nearestEdge(
        to point: WorkflowPoint,
        in graph: WorkflowGraph,
        excludingIncidentTo nodeID: UUID? = nil,
        threshold: Double = wireInsertThreshold
    ) -> (edge: WorkflowEdge, distance: Double)? {
        guard point.isFinite, threshold.isFinite, threshold >= 0 else { return nil }
        let nodesByID = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var best: (edge: WorkflowEdge, distance: Double)?
        for edge in graph.edges {
            if let nodeID, edge.fromNode == nodeID || edge.toNode == nodeID {
                continue
            }
            guard let source = nodesByID[edge.fromNode],
                  let target = nodesByID[edge.toNode],
                  source.position.isFinite,
                  target.position.isFinite else {
                continue
            }
            let p0 = outputPortPosition(for: source, port: edge.fromPort)
            let p3 = inputPortPosition(for: target)
            let (c1, c2) = cubicControlPoints(from: p0, to: p3)
            let distance = distanceFromPoint(point, toCubicFrom: p0, c1: c1, c2: c2, to: p3)
            guard distance <= threshold else { continue }
            if let currentBest = best {
                if distance < currentBest.distance ||
                    (distance == currentBest.distance && edge.id.uuidString < currentBest.edge.id.uuidString) {
                    best = (edge, distance)
                }
            } else {
                best = (edge, distance)
            }
        }
        return best
    }

    private static func squaredDistanceFromPoint(
        _ p: WorkflowPoint,
        toSegmentFrom a: WorkflowPoint,
        to b: WorkflowPoint
    ) -> Double {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lengthSquared = abx * abx + aby * aby
        if lengthSquared <= 1e-12 {
            let dx = p.x - a.x
            let dy = p.y - a.y
            return dx * dx + dy * dy
        }
        let apx = p.x - a.x
        let apy = p.y - a.y
        let projection = max(0.0, min(1.0, (apx * abx + apy * aby) / lengthSquared))
        let closestX = a.x + projection * abx
        let closestY = a.y + projection * aby
        let dx = p.x - closestX
        let dy = p.y - closestY
        return dx * dx + dy * dy
    }
}

// MARK: - Snapping & Alignment Guides

public struct WorkflowAlignmentGuide: Equatable, Sendable {
    public enum Axis: String, Sendable {
        case horizontal
        case vertical
    }

    public let axis: Axis
    public let coordinate: Double

    public init(axis: Axis, coordinate: Double) {
        self.axis = axis
        self.coordinate = coordinate
    }
}

public enum WorkflowCanvasSnapping: Sendable {
    public static func snappedPosition(
        _ proposed: WorkflowPoint,
        draggingNodeID: UUID,
        in graph: WorkflowGraph,
        gridStep: Double = WorkflowCanvasGeometry.snapGridStep,
        alignThreshold: Double = WorkflowCanvasGeometry.alignThreshold
    ) -> (position: WorkflowPoint, guides: [WorkflowAlignmentGuide]) {
        guard proposed.isFinite else {
            let fallback = graph.node(id: draggingNodeID)?.position
            let safe = (fallback?.isFinite == true ? fallback : nil) ?? .zero
            return (safe, [])
        }

        let effectiveThreshold = (alignThreshold.isFinite && alignThreshold >= 0) ? alignThreshold : 0
        let effectiveGrid = (gridStep.isFinite && gridStep > 0) ? gridStep : 0
        let draggingHeight = graph.node(id: draggingNodeID).map(WorkflowCanvasGeometry.nodeHeight(for:))
            ?? WorkflowCanvasGeometry.nodeBaseHeight

        let siblings = graph.nodes
            .filter { $0.id != draggingNodeID && $0.position.isFinite }
            .sorted { $0.id.uuidString < $1.id.uuidString }

        // Vertical guide (align X origin / center — nodeWidth is uniform across nodes).
        var bestX: (delta: Double, snapped: Double, guide: Double)?
        // Horizontal guide (align Y top origin or vertical center).
        var bestY: (delta: Double, snapped: Double, guide: Double)?

        let proposedCenterY = proposed.y + draggingHeight / 2.0

        for sibling in siblings {
            let dx = abs(proposed.x - sibling.position.x)
            if dx <= effectiveThreshold {
                if bestX == nil || dx < bestX!.delta {
                    bestX = (dx, sibling.position.x, sibling.position.x)
                }
            }

            let dyOrigin = abs(proposed.y - sibling.position.y)
            if dyOrigin <= effectiveThreshold {
                if bestY == nil || dyOrigin < bestY!.delta {
                    bestY = (dyOrigin, sibling.position.y, sibling.position.y)
                }
            }

            let siblingHeight = WorkflowCanvasGeometry.nodeHeight(for: sibling)
            let siblingCenterY = sibling.position.y + siblingHeight / 2.0
            let dyCenter = abs(proposedCenterY - siblingCenterY)
            if dyCenter <= effectiveThreshold {
                let candidateY = siblingCenterY - draggingHeight / 2.0
                if bestY == nil || dyCenter < bestY!.delta {
                    bestY = (dyCenter, candidateY, siblingCenterY)
                }
            }
        }

        var guides: [WorkflowAlignmentGuide] = []
        let finalX: Double
        if let match = bestX {
            finalX = match.snapped
            guides.append(WorkflowAlignmentGuide(axis: .vertical, coordinate: match.guide))
        } else if effectiveGrid > 0 {
            finalX = (proposed.x / effectiveGrid).rounded() * effectiveGrid
        } else {
            finalX = proposed.x
        }

        let finalY: Double
        if let match = bestY {
            finalY = match.snapped
            guides.append(WorkflowAlignmentGuide(axis: .horizontal, coordinate: match.guide))
        } else if effectiveGrid > 0 {
            finalY = (proposed.y / effectiveGrid).rounded() * effectiveGrid
        } else {
            finalY = proposed.y
        }

        return (WorkflowPoint(x: finalX, y: finalY), guides)
    }
}

// MARK: - Viewport Bounds & Fit Transform

public enum WorkflowCanvasViewport: Sendable {
    public static func contentBounds(
        for graph: WorkflowGraph,
        padding: Double = 40
    ) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let safePadding = (padding.isFinite && padding >= 0) ? padding : 0
        let finiteNodes = graph.nodes.filter { $0.position.isFinite }
        guard let first = finiteNodes.first else {
            return (
                minX: -safePadding,
                minY: -safePadding,
                maxX: safePadding,
                maxY: safePadding
            )
        }

        var minX = first.position.x
        var minY = first.position.y
        var maxX = first.position.x + WorkflowCanvasGeometry.nodeWidth
        var maxY = first.position.y + WorkflowCanvasGeometry.nodeHeight(for: first)

        for node in finiteNodes.dropFirst() {
            minX = min(minX, node.position.x)
            minY = min(minY, node.position.y)
            maxX = max(maxX, node.position.x + WorkflowCanvasGeometry.nodeWidth)
            maxY = max(maxY, node.position.y + WorkflowCanvasGeometry.nodeHeight(for: node))
        }

        return (
            minX: minX - safePadding,
            minY: minY - safePadding,
            maxX: maxX + safePadding,
            maxY: maxY + safePadding
        )
    }

    public static func fitTransform(
        graph: WorkflowGraph,
        viewportWidth: Double,
        viewportHeight: Double,
        padding: Double = 48,
        minZoom: Double = 0.35,
        maxZoom: Double = 1.5
    ) -> (offset: WorkflowPoint, zoom: Double) {
        guard viewportWidth.isFinite, viewportWidth > 0,
              viewportHeight.isFinite, viewportHeight > 0 else {
            return (.zero, 1.0)
        }
        let lo = (minZoom.isFinite && minZoom > 0) ? minZoom : 0.35
        let hi = (maxZoom.isFinite && maxZoom >= lo) ? maxZoom : max(lo, 1.5)
        let bounds = contentBounds(for: graph, padding: padding)
        let contentWidth = max(1.0, bounds.maxX - bounds.minX)
        let contentHeight = max(1.0, bounds.maxY - bounds.minY)
        let rawZoom = min(viewportWidth / contentWidth, viewportHeight / contentHeight)
        let zoom = min(hi, max(lo, rawZoom))

        let centerX = (bounds.minX + bounds.maxX) / 2.0
        let centerY = (bounds.minY + bounds.maxY) / 2.0
        let offset = WorkflowPoint(
            x: viewportWidth / 2.0 - centerX * zoom,
            y: viewportHeight / 2.0 - centerY * zoom
        )
        return (offset, zoom)
    }
}

// MARK: - Bounded Value-Type Undo / Redo Stack

public struct WorkflowDraftSnapshot: Equatable, Sendable {
    public var graph: WorkflowGraph
    public var unify: [AutomationUnifyStep]
    public var audioMatch: [AutomationAudioMatchStep]
    public var composite: [AutomationCompositeStep]

    public init(
        graph: WorkflowGraph,
        unify: [AutomationUnifyStep] = [],
        audioMatch: [AutomationAudioMatchStep] = [],
        composite: [AutomationCompositeStep] = []
    ) {
        self.graph = graph
        self.unify = unify
        self.audioMatch = audioMatch
        self.composite = composite
    }
}

public struct WorkflowGraphUndoStack: Equatable, Sendable {
    public static let defaultMaxEntries = 100

    private struct Entry: Equatable, Sendable {
        var snapshot: WorkflowDraftSnapshot
        var label: String
        var coalesceKey: String?
    }

    public let maxEntries: Int
    private var undoEntries: [Entry] = []
    private var redoEntries: [Entry] = []

    public init(maxEntries: Int = WorkflowGraphUndoStack.defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    public var undoCount: Int { undoEntries.count }
    public var redoCount: Int { redoEntries.count }
    public var canUndo: Bool { !undoEntries.isEmpty }
    public var canRedo: Bool { !redoEntries.isEmpty }
    public var undoLabel: String? { undoEntries.last?.label }
    public var redoLabel: String? { redoEntries.last?.label }

    public mutating func record(
        before: WorkflowDraftSnapshot,
        label: String,
        coalesceKey: String? = nil
    ) {
        redoEntries.removeAll()
        if let key = coalesceKey, !key.isEmpty,
           let lastIndex = undoEntries.indices.last,
           undoEntries[lastIndex].coalesceKey == key {
            // Keep the earliest `before` snapshot for this edit burst and refresh the action label.
            undoEntries[lastIndex].label = label
            return
        }
        undoEntries.append(Entry(snapshot: before, label: label, coalesceKey: coalesceKey))
        if undoEntries.count > maxEntries {
            undoEntries.removeFirst(undoEntries.count - maxEntries)
        }
    }

    public mutating func undo(current: WorkflowDraftSnapshot) -> WorkflowDraftSnapshot? {
        guard let entry = undoEntries.popLast() else { return nil }
        redoEntries.append(Entry(snapshot: current, label: entry.label, coalesceKey: nil))
        if redoEntries.count > maxEntries {
            redoEntries.removeFirst(redoEntries.count - maxEntries)
        }
        return entry.snapshot
    }

    public mutating func redo(current: WorkflowDraftSnapshot) -> WorkflowDraftSnapshot? {
        guard let entry = redoEntries.popLast() else { return nil }
        undoEntries.append(Entry(snapshot: current, label: entry.label, coalesceKey: nil))
        if undoEntries.count > maxEntries {
            undoEntries.removeFirst(undoEntries.count - maxEntries)
        }
        return entry.snapshot
    }

    public mutating func record(
        before: WorkflowGraph,
        label: String,
        coalesceKey: String? = nil
    ) {
        record(before: WorkflowDraftSnapshot(graph: before), label: label, coalesceKey: coalesceKey)
    }

    public mutating func undo(current: WorkflowGraph) -> WorkflowGraph? {
        undo(current: WorkflowDraftSnapshot(graph: current))?.graph
    }

    public mutating func redo(current: WorkflowGraph) -> WorkflowGraph? {
        redo(current: WorkflowDraftSnapshot(graph: current))?.graph
    }

    public mutating func clear() {
        undoEntries.removeAll()
        redoEntries.removeAll()
    }
}

// MARK: - Deterministic List Tree Projection

public struct WorkflowListTreeItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let nodeID: UUID
    public let depth: Int
    public let branchBadge: String?
    public let branchPort: WorkflowPort?
    public let isMergeReference: Bool
    public let node: WorkflowNode

    public init(
        id: String,
        nodeID: UUID,
        depth: Int,
        branchBadge: String?,
        branchPort: WorkflowPort?,
        isMergeReference: Bool,
        node: WorkflowNode
    ) {
        self.id = id
        self.nodeID = nodeID
        self.depth = depth
        self.branchBadge = branchBadge
        self.branchPort = branchPort
        self.isMergeReference = isMergeReference
        self.node = node
    }
}

public extension WorkflowGraph {
    /// Projects the DAG into a deterministic indented tree suitable for `List` mode.
    /// Traverses from `.input` (`.trueBranch` before `.falseBranch`, `.route(0..<n)` then `.elseBranch`, `.out`),
    /// emits compact `isMergeReference: true` rows when a `.merge` node is reached from subsequent branches,
    /// and appends any disconnected non-input nodes at depth 0 under `"Unconnected"`.
    func listTreeProjection() -> [WorkflowListTreeItem] {
        let nodesByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var outgoingByNode: [UUID: [WorkflowEdge]] = [:]
        for edge in edges {
            outgoingByNode[edge.fromNode, default: []].append(edge)
        }
        for key in outgoingByNode.keys {
            outgoingByNode[key]?.sort { lhs, rhs in
                if lhs.fromPort.sortPriority != rhs.fromPort.sortPriority {
                    return lhs.fromPort.sortPriority < rhs.fromPort.sortPriority
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }

        var items: [WorkflowListTreeItem] = []
        var visited: Set<UUID> = []
        var expandedMerges: Set<UUID> = []
        var occurrenceCounts: [UUID: Int] = [:]

        func makeRowID(for nodeID: UUID) -> String {
            let count = occurrenceCounts[nodeID, default: 0]
            occurrenceCounts[nodeID] = count + 1
            return count == 0 ? nodeID.uuidString : "\(nodeID.uuidString)#\(count)"
        }

        func badgeForEdge(_ edge: WorkflowEdge, from source: WorkflowNode) -> (badge: String?, port: WorkflowPort?, indents: Bool) {
            switch edge.fromPort {
            case .trueBranch:
                return ("True", .trueBranch, true)
            case .falseBranch:
                return ("False", .falseBranch, true)
            case .elseBranch:
                return ("Else", .elseBranch, true)
            case .route(let index):
                if case .switchRoute(let cases) = source.kind, cases.indices.contains(index) {
                    let trimmed = cases[index].label.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = trimmed.isEmpty ? "Case \(index + 1)" : trimmed
                    return (label, .route(index), true)
                }
                return ("Case \(index + 1)", .route(index), true)
            case .out, .in:
                return (nil, nil, false)
            }
        }

        func visit(
            nodeID: UUID,
            depth: Int,
            incomingBadge: String?,
            incomingPort: WorkflowPort?,
            activePath: inout Set<UUID>
        ) {
            guard let node = nodesByID[nodeID] else { return }
            if activePath.contains(nodeID) { return }

            if case .merge = node.kind {
                if expandedMerges.contains(nodeID) {
                    items.append(WorkflowListTreeItem(
                        id: makeRowID(for: nodeID),
                        nodeID: nodeID,
                        depth: depth,
                        branchBadge: incomingBadge ?? "Merge",
                        branchPort: incomingPort,
                        isMergeReference: true,
                        node: node
                    ))
                    return
                }
                expandedMerges.insert(nodeID)
                visited.insert(nodeID)
                items.append(WorkflowListTreeItem(
                    id: makeRowID(for: nodeID),
                    nodeID: nodeID,
                    depth: depth,
                    branchBadge: incomingBadge ?? "Merge",
                    branchPort: incomingPort,
                    isMergeReference: false,
                    node: node
                ))
            } else {
                guard !visited.contains(nodeID) else { return }
                visited.insert(nodeID)
                items.append(WorkflowListTreeItem(
                    id: makeRowID(for: nodeID),
                    nodeID: nodeID,
                    depth: depth,
                    branchBadge: incomingBadge,
                    branchPort: incomingPort,
                    isMergeReference: false,
                    node: node
                ))
            }

            activePath.insert(nodeID)
            for edge in outgoingByNode[nodeID, default: []] {
                let info = badgeForEdge(edge, from: node)
                visit(
                    nodeID: edge.toNode,
                    depth: info.indents ? depth + 1 : depth,
                    incomingBadge: info.badge,
                    incomingPort: info.port,
                    activePath: &activePath
                )
            }
            activePath.remove(nodeID)
        }

        if let input = inputNode {
            visited.insert(input.id)
            var activePath: Set<UUID> = [input.id]
            for edge in outgoingByNode[input.id, default: []] {
                visit(
                    nodeID: edge.toNode,
                    depth: 0,
                    incomingBadge: nil,
                    incomingPort: nil,
                    activePath: &activePath
                )
            }
        }

        // Append any disconnected non-input nodes deterministically at depth 0 under "Unconnected".
        let unvisitedIDs = Set(nodes.filter { !$0.isInput && !visited.contains($0.id) }.map(\.id))
        if !unvisitedIDs.isEmpty {
            var unvisitedInDegree: [UUID: Int] = Dictionary(uniqueKeysWithValues: unvisitedIDs.map { ($0, 0) })
            for edge in edges where unvisitedIDs.contains(edge.fromNode) && unvisitedIDs.contains(edge.toNode) {
                unvisitedInDegree[edge.toNode, default: 0] += 1
            }

            let orderByPosition: (WorkflowNode, WorkflowNode) -> Bool = { lhs, rhs in
                if lhs.position.x != rhs.position.x { return lhs.position.x < rhs.position.x }
                if lhs.position.y != rhs.position.y { return lhs.position.y < rhs.position.y }
                return lhs.id.uuidString < rhs.id.uuidString
            }

            let disconnectedRoots = nodes
                .filter { unvisitedIDs.contains($0.id) && unvisitedInDegree[$0.id, default: 0] == 0 }
                .sorted(by: orderByPosition)

            for root in disconnectedRoots where !visited.contains(root.id) {
                var activePath: Set<UUID> = []
                visit(
                    nodeID: root.id,
                    depth: 0,
                    incomingBadge: "Unconnected",
                    incomingPort: nil,
                    activePath: &activePath
                )
            }

            // Fallback for any remaining nodes (for example in an unvalidated disconnected cycle).
            let stillRemaining = nodes
                .filter { !$0.isInput && !visited.contains($0.id) }
                .sorted(by: orderByPosition)
            for node in stillRemaining where !visited.contains(node.id) {
                var activePath: Set<UUID> = []
                visit(
                    nodeID: node.id,
                    depth: 0,
                    incomingBadge: "Unconnected",
                    incomingPort: nil,
                    activePath: &activePath
                )
            }
        }

        return items
    }
}

// MARK: - Node Preflight & Summaries

public enum WorkflowNodePreflight: Equatable, Sendable {
    case onDevice
    case requiresVideo
    case warning(String)
    case bypassed

    public var displayTitle: String {
        switch self {
        case .onDevice: "On-Device"
        case .requiresVideo: "Video Only"
        case .warning(let message): message
        case .bypassed: "Bypassed"
        }
    }

    public var symbolName: String {
        switch self {
        case .onDevice: "checkmark.seal"
        case .requiresVideo: "film"
        case .warning: "exclamationmark.triangle"
        case .bypassed: "pause.circle"
        }
    }
}

public extension WorkflowNode {
    func parameterSummary(availableStyleTitles: [String: String] = [:]) -> String {
        switch kind {
        case .input:
            return "Selected media"
        case .step(let step):
            return step.parameterSummary(availableStyleTitles: availableStyleTitles)
        case .ifElse(let condition):
            return condition.summary
        case .switchRoute(let cases):
            guard !cases.isEmpty else { return "No routes" }
            if cases.count <= 3 {
                let labels = cases.enumerated().map { index, routeCase in
                    let trimmed = routeCase.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? "Case \(index + 1)" : trimmed
                }
                return (labels + ["Else"]).joined(separator: " · ")
            }
            return "\(cases.count) routes · Else"
        case .filter(let condition):
            return "Keep if \(condition.summary)"
        case .merge:
            return "Combine branches"
        case .exportPreset(let target):
            var parts = [target.presetID]
            switch target.kind {
            case .any:
                parts.append("All Media")
            case .photo:
                parts.append("Photos")
            case .video:
                parts.append("Videos")
            }
            if let aspect = target.aspect {
                parts.append(aspect == "set" ? "Fit Aspect" : "Keep Aspect")
            }
            return parts.joined(separator: " · ")
        case .unify:
            return "Assemble Unify reel"
        case .audioMatch:
            return "Match audio loudness & tone"
        case .composite:
            return "Apply Composite scenes"
        }
    }

    var preflightStatus: WorkflowNodePreflight {
        guard enabled else { return .bypassed }
        switch kind {
        case .step(let step):
            let hasFramingMask = step.usesClickSmartMasks || step.usesObjectSmartMasks
            if hasFramingMask && step.usesPointFocusDepth {
                let maskName = step.usesClickSmartMasks && step.usesObjectSmartMasks
                    ? "Click/Object mask"
                    : (step.usesClickSmartMasks ? "Click mask" : "Object mask")
                return .warning("\(maskName) and depth focus point depend on source framing.")
            }
            if step.usesClickSmartMasks && step.usesObjectSmartMasks {
                return .warning("Click and object masks are specific to source framing; review on target media.")
            }
            if step.usesClickSmartMasks {
                return .warning("Click mask is specific to source framing; review prompts on target media.")
            }
            if step.usesObjectSmartMasks {
                return .warning("Object mask is specific to source framing; review seeds or map to Subject on target media.")
            }
            if step.usesPointFocusDepth {
                return .warning("Depth focus point is specific to source framing; consider Auto Foreground.")
            }
            if step.requiresVideo {
                return .requiresVideo
            }
            return .onDevice
        case .unify, .audioMatch, .composite:
            return .requiresVideo
        case .exportPreset(let target):
            return target.kind == .video ? .requiresVideo : .onDevice
        case .input, .ifElse, .switchRoute, .filter, .merge:
            return .onDevice
        }
    }
}
