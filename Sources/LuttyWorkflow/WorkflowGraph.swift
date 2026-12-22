import CryptoKit
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

public struct WorkflowPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public static let zero = WorkflowPoint(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isFinite: Bool { x.isFinite && y.isFinite }

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(in: raw, allowed: ["x", "y"], context: "workflow point")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        guard x.isFinite, y.isFinite else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Workflow node coordinates must be finite."
            ))
        }
        self.x = x
        self.y = y
    }
}

public enum WorkflowPort: Hashable, Codable, Sendable {
    case `in`
    case out
    case trueBranch
    case falseBranch
    case elseBranch
    case route(Int)

    public var rawToken: String {
        switch self {
        case .in: "in"
        case .out: "out"
        case .trueBranch: "true"
        case .falseBranch: "false"
        case .elseBranch: "else"
        case .route(let index): "route:\(index)"
        }
    }

    public init?(rawToken: String) {
        switch rawToken {
        case "in":
            self = .in
        case "out":
            self = .out
        case "true":
            self = .trueBranch
        case "false":
            self = .falseBranch
        case "else":
            self = .elseBranch
        default:
            guard rawToken.hasPrefix("route:") else { return nil }
            let suffix = String(rawToken.dropFirst("route:".count))
            guard let index = Int(suffix), index >= 0, String(index) == suffix else { return nil }
            self = .route(index)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let token = try container.decode(String.self)
        guard let port = Self(rawToken: token) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid workflow port token '\(token)'."
            )
        }
        self = port
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawToken)
    }

    package var sortPriority: Int {
        switch self {
        case .in: -1
        case .out: 0
        case .trueBranch: 0
        case .falseBranch: 1
        case .route(let index): index
        case .elseBranch: 10_000
        }
    }
}

public struct WorkflowRouteCase: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var label: String
    public var condition: WorkflowCondition

    public init(id: UUID = UUID(), label: String, condition: WorkflowCondition) {
        self.id = id
        self.label = label
        self.condition = condition
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, condition
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(in: raw, allowed: ["id", "label", "condition"], context: "workflow route case")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        condition = try container.decode(WorkflowCondition.self, forKey: .condition)
    }

    /// Plain-English sentence generated from this route case's condition (`UX-241`).
    public var sentence: String { condition.sentence }

    /// True when `label` is empty or a generic placeholder such as `"Case 1"` / `"Case 2"`.
    public var hasGenericLabel: Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("case ") else { return false }
        let suffix = lower.dropFirst("case ".count).trimmingCharacters(in: .whitespaces)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }

    /// Display label for Switch output ports (`UX-241`): uses the custom case title when meaningful,
    /// or falls back to the generated sentence summary instead of `"Case 1"` / `"Case 2"`.
    public var portSummary: String {
        if !hasGenericLabel {
            return label.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return condition.sentence
    }
}

public struct WorkflowExportTarget: Codable, Equatable, Sendable {
    public enum MediaScope: String, CaseIterable, Codable, Equatable, Sendable {
        case any
        case photo
        case video
    }

    public var presetID: String
    public var kind: MediaScope
    public var aspect: String?
    public var includeLocation: Bool?
    public var settings: [String: String]?

    public init(
        presetID: String,
        kind: MediaScope = .any,
        aspect: String? = nil,
        includeLocation: Bool? = nil,
        settings: [String: String]? = nil
    ) {
        self.presetID = presetID
        self.kind = kind
        self.aspect = aspect
        self.includeLocation = includeLocation
        self.settings = settings
    }

    /// Presets that used to include location have no "Default": saving always writes a choice for them, so the
    /// inspector shows one too.
    public var needsLocationChoice: Bool { ExportPresetCatalog.includedLocationBeforeOptIn.contains(presetID) }

    /// This target with another preset. A preset that needs a location choice starts at leaving it out.
    public func choosing(presetID: String) -> WorkflowExportTarget {
        var target = self
        target.presetID = presetID
        if target.needsLocationChoice, target.includeLocation == nil { target.includeLocation = false }
        return target
    }

    private enum CodingKeys: String, CodingKey {
        case presetID, kind, aspect, includeLocation, settings
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(
            in: raw,
            allowed: ["presetID", "kind", "aspect", "includeLocation", "settings"],
            context: "workflow export target"
        )
        let container = try decoder.container(keyedBy: CodingKeys.self)
        presetID = try container.decode(String.self, forKey: .presetID)
        kind = try container.decodeIfPresent(MediaScope.self, forKey: .kind) ?? .any
        aspect = try container.decodeIfPresent(String.self, forKey: .aspect)
        // Saved before location became opt-in, a target with no choice of its own followed its preset, and
        // these presets included location. `encode` always writes a choice for them, so none means from before.
        includeLocation = try container.decodeIfPresent(Bool.self, forKey: .includeLocation)
            ?? (ExportPresetCatalog.includedLocationBeforeOptIn.contains(presetID) ? true : nil)
        settings = try container.decodeIfPresent([String: String].self, forKey: .settings)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(presetID, forKey: .presetID)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(aspect, forKey: .aspect)
        let savedLocation = includeLocation
            ?? (ExportPresetCatalog.includedLocationBeforeOptIn.contains(presetID) ? false : nil)
        try container.encodeIfPresent(savedLocation, forKey: .includeLocation)
        try container.encodeIfPresent(settings, forKey: .settings)
    }

    public func validate() throws {
        let trimmed = presetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, presetID.utf8.count <= 128 else {
            throw LuttyError.message("Workflow export preset ID must be non-empty and at most 128 bytes.")
        }
        if let aspect, aspect != "keep", aspect != "set" {
            throw LuttyError.message("Workflow export aspect must be 'keep' or 'set'.")
        }
        if let settings {
            guard settings.count <= 64,
                  settings.allSatisfy({ $0.key.utf8.count <= 128 && $0.value.utf8.count <= 512 }) else {
                throw LuttyError.message("Workflow export settings exceed allowed bounds.")
            }
        }
    }

    public func applies(toIsVideo isVideo: Bool) -> Bool {
        switch kind {
        case .any: true
        case .photo: !isVideo
        case .video: isVideo
        }
    }
}

public struct WorkflowNode: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case input
        case step(AutomationStep)
        case ifElse(WorkflowCondition)
        case switchRoute([WorkflowRouteCase])
        case filter(WorkflowCondition)
        case merge
        case exportPreset(WorkflowExportTarget)
        case unify
        case audioMatch
        case composite

        private enum Tag: String, Codable {
            case input, step, ifElse, switchRoute, filter, merge, exportPreset, unify, audioMatch, composite
        }

        private enum CodingKeys: String, CodingKey {
            case kind, step, condition, cases, target
        }

        public init(from decoder: Decoder) throws {
            let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let tag = try container.decode(Tag.self, forKey: .kind)
            let allowed: Set<String> = switch tag {
            case .input, .merge, .unify, .audioMatch, .composite: ["kind"]
            case .step: ["kind", "step"]
            case .ifElse, .filter: ["kind", "condition"]
            case .switchRoute: ["kind", "cases"]
            case .exportPreset: ["kind", "target"]
            }
            try rejectUnknownWorkflowKeys(in: raw, allowed: allowed, context: "workflow node kind")

            switch tag {
            case .input: self = .input
            case .step:
                let rawStep = try container.nestedContainer(keyedBy: WorkflowCodingKey.self, forKey: .step)
                try rejectUnknownWorkflowKeys(in: rawStep, allowed: AutomationStep.allowedCodingKeys, context: "workflow step")
                self = .step(try container.decode(AutomationStep.self, forKey: .step))
            case .ifElse: self = .ifElse(try container.decode(WorkflowCondition.self, forKey: .condition))
            case .switchRoute: self = .switchRoute(try container.decode([WorkflowRouteCase].self, forKey: .cases))
            case .filter: self = .filter(try container.decode(WorkflowCondition.self, forKey: .condition))
            case .merge: self = .merge
            case .exportPreset: self = .exportPreset(try container.decode(WorkflowExportTarget.self, forKey: .target))
            case .unify: self = .unify
            case .audioMatch: self = .audioMatch
            case .composite: self = .composite
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .input:
                try container.encode(Tag.input, forKey: .kind)
            case .step(let step):
                try container.encode(Tag.step, forKey: .kind)
                try container.encode(step, forKey: .step)
            case .ifElse(let condition):
                try container.encode(Tag.ifElse, forKey: .kind)
                try container.encode(condition, forKey: .condition)
            case .switchRoute(let cases):
                try container.encode(Tag.switchRoute, forKey: .kind)
                try container.encode(cases, forKey: .cases)
            case .filter(let condition):
                try container.encode(Tag.filter, forKey: .kind)
                try container.encode(condition, forKey: .condition)
            case .merge:
                try container.encode(Tag.merge, forKey: .kind)
            case .exportPreset(let target):
                try container.encode(Tag.exportPreset, forKey: .kind)
                try container.encode(target, forKey: .target)
            case .unify:
                try container.encode(Tag.unify, forKey: .kind)
            case .audioMatch:
                try container.encode(Tag.audioMatch, forKey: .kind)
            case .composite:
                try container.encode(Tag.composite, forKey: .kind)
            }
        }

        public var tagName: String {
            switch self {
            case .input: "input"
            case .step: "step"
            case .ifElse: "ifElse"
            case .switchRoute: "switchRoute"
            case .filter: "filter"
            case .merge: "merge"
            case .exportPreset: "exportPreset"
            case .unify: "unify"
            case .audioMatch: "audioMatch"
            case .composite: "composite"
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    public var title: String?
    public var enabled: Bool
    public var position: WorkflowPoint

    public init(
        id: UUID = UUID(),
        kind: Kind,
        title: String? = nil,
        enabled: Bool = true,
        position: WorkflowPoint = .zero
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.enabled = enabled
        self.position = position
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, enabled, position
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(
            in: raw,
            allowed: ["id", "kind", "title", "enabled", "position"],
            context: "workflow node"
        )
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        position = try container.decode(WorkflowPoint.self, forKey: .position)
    }

    public var allowedOutgoingPorts: [WorkflowPort] {
        switch kind {
        case .input, .step, .filter, .merge, .exportPreset, .unify, .audioMatch, .composite:
            [.out]
        case .ifElse:
            [.trueBranch, .falseBranch]
        case .switchRoute(let cases):
            (0..<cases.count).map { .route($0) } + [.elseBranch]
        }
    }

    public var primaryOutgoingPort: WorkflowPort {
        switch kind {
        case .ifElse:
            return .trueBranch
        case .switchRoute(let cases):
            return cases.isEmpty ? .elseBranch : .route(0)
        default:
            return .out
        }
    }

    public var displayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        switch kind {
        case .input: return "Input Media"
        case .step(let step): return step.title
        case .ifElse: return "If / Else"
        case .switchRoute: return "Switch"
        case .filter: return "Filter"
        case .merge: return "Merge"
        case .exportPreset(let target): return "Export: \(target.presetID)"
        case .unify: return "Reel"
        case .audioMatch: return "Match Audio"
        case .composite: return "Composite"
        }
    }

    public var allowsMultipleIncomingEdges: Bool {
        if case .merge = kind { return true }
        return false
    }

    public var isInput: Bool {
        if case .input = kind { return true }
        return false
    }

    /// Category noun used in contextual inspector mastheads and named Undo entries (`UX-240`).
    public var kindNoun: String {
        switch kind {
        case .input: "Input Media"
        case .step: "Step"
        case .ifElse, .switchRoute: "Branch"
        case .filter: "Filter"
        case .merge: "Merge"
        case .exportPreset: "Export"
        case .unify: "Reel"
        case .audioMatch: "Match Audio"
        case .composite: "Composite"
        }
    }

    /// Contextual right-hand inspector masthead (`UX-240`), e.g. `"Step: Style · Warm"` or `"Branch: If / Else"`.
    public var inspectorMastheadTitle: String {
        switch kind {
        case .input:
            return displayTitle
        case .step:
            return "Step: \(displayTitle)"
        case .ifElse, .switchRoute:
            return "Branch: \(displayTitle)"
        case .filter:
            return "Filter: \(displayTitle)"
        case .merge:
            return "Merge: \(displayTitle)"
        case .exportPreset:
            return displayTitle.hasPrefix("Export:") ? displayTitle : "Export: \(displayTitle)"
        case .unify, .audioMatch, .composite:
            return "Step: \(displayTitle)"
        }
    }

    /// Human-readable output port label (`UX-241`), using Switch case summaries instead of `"Case 1"`.
    public func portDisplayLabel(for port: WorkflowPort) -> String {
        switch port {
        case .in: return "In"
        case .out: return "Out"
        case .trueBranch: return "True"
        case .falseBranch: return "False"
        case .elseBranch: return "Else"
        case .route(let index):
            if case .switchRoute(let cases) = kind, cases.indices.contains(index) {
                return cases[index].portSummary
            }
            return "Route \(index + 1)"
        }
    }
}

public struct WorkflowEdge: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var fromNode: UUID
    public var fromPort: WorkflowPort
    public var toNode: UUID
    public var toPort: WorkflowPort

    public init(
        id: UUID = UUID(),
        fromNode: UUID,
        fromPort: WorkflowPort,
        toNode: UUID,
        toPort: WorkflowPort = .in
    ) {
        self.id = id
        self.fromNode = fromNode
        self.fromPort = fromPort
        self.toNode = toNode
        self.toPort = toPort
    }

    private enum CodingKeys: String, CodingKey {
        case id, fromNode, fromPort, toNode, toPort
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(
            in: raw,
            allowed: ["id", "fromNode", "fromPort", "toNode", "toPort"],
            context: "workflow edge"
        )
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fromNode = try container.decode(UUID.self, forKey: .fromNode)
        fromPort = try container.decode(WorkflowPort.self, forKey: .fromPort)
        toNode = try container.decode(UUID.self, forKey: .toNode)
        toPort = try container.decode(WorkflowPort.self, forKey: .toPort)
    }
}

public struct WorkflowGraph: Codable, Equatable, Sendable {
    public static let maxNodes = 256
    public static let maxEdges = 1_024
    public static let maxSwitchCases = 32

    public var nodes: [WorkflowNode]
    public var edges: [WorkflowEdge]

    public init(nodes: [WorkflowNode], edges: [WorkflowEdge] = []) {
        self.nodes = nodes
        self.edges = edges
    }

    private enum CodingKeys: String, CodingKey {
        case nodes, edges
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: WorkflowCodingKey.self)
        try rejectUnknownWorkflowKeys(in: raw, allowed: ["nodes", "edges"], context: "workflow graph")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nodes = try container.decode([WorkflowNode].self, forKey: .nodes)
        edges = try container.decode([WorkflowEdge].self, forKey: .edges)
    }

    public var inputNode: WorkflowNode? {
        nodes.first(where: \.isInput)
    }

    public func node(id: UUID) -> WorkflowNode? {
        nodes.first(where: { $0.id == id })
    }

    // MARK: - Validation & Topological Order

    public func validate() throws {
        guard (1...Self.maxNodes).contains(nodes.count) else {
            throw LuttyError.message("Workflow graphs need between 1 and \(Self.maxNodes) nodes.")
        }
        guard edges.count <= Self.maxEdges else {
            throw LuttyError.message("Workflow graphs support at most \(Self.maxEdges) connections.")
        }

        var nodesByID: [UUID: WorkflowNode] = [:]
        nodesByID.reserveCapacity(nodes.count)
        var inputNodes: [WorkflowNode] = []

        for node in nodes {
            guard nodesByID[node.id] == nil else {
                throw LuttyError.message("Workflow graph nodes must have distinct identifiers.")
            }
            guard node.position.isFinite else {
                throw LuttyError.message("Workflow node coordinates must be finite.")
            }
            if let title = node.title, title.utf8.count > 512 {
                throw LuttyError.message("Workflow node titles must be at most 512 bytes.")
            }
            switch node.kind {
            case .input:
                inputNodes.append(node)
            case .step(let step):
                try step.validate()
            case .ifElse(let condition):
                try condition.validate()
            case .filter(let condition):
                try condition.validate()
            case .switchRoute(let cases):
                guard (1...Self.maxSwitchCases).contains(cases.count) else {
                    throw LuttyError.message("Switch nodes need between 1 and \(Self.maxSwitchCases) cases.")
                }
                guard Set(cases.map(\.id)).count == cases.count else {
                    throw LuttyError.message("Switch cases must have distinct identifiers.")
                }
                for routeCase in cases {
                    let trimmed = routeCase.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, routeCase.label.utf8.count <= 128 else {
                        throw LuttyError.message("Switch case labels must be non-empty and at most 128 bytes.")
                    }
                    try routeCase.condition.validate()
                }
            case .exportPreset(let target):
                try target.validate()
            case .merge, .unify, .audioMatch, .composite:
                break
            }
            nodesByID[node.id] = node
        }

        guard inputNodes.count == 1, let input = inputNodes.first else {
            throw LuttyError.message("Workflow graphs must contain exactly one Input node.")
        }
        guard input.enabled else {
            throw LuttyError.message("The Input node cannot be disabled.")
        }

        struct PortKey: Hashable {
            let nodeID: UUID
            let port: WorkflowPort
        }
        struct WireKey: Hashable {
            let fromNode: UUID
            let fromPort: WorkflowPort
            let toNode: UUID
            let toPort: WorkflowPort
        }

        var edgeIDs: Set<UUID> = []
        edgeIDs.reserveCapacity(edges.count)
        var seenWires: Set<WireKey> = []
        var outgoingPortsUsed: Set<PortKey> = []
        var incomingCounts: [UUID: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        var adjacency: [UUID: [UUID]] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, []) })

        for edge in edges {
            guard edgeIDs.insert(edge.id).inserted else {
                throw LuttyError.message("Workflow graph edges must have distinct identifiers.")
            }
            guard let source = nodesByID[edge.fromNode], let destination = nodesByID[edge.toNode] else {
                throw LuttyError.message("Workflow edge references a node that does not exist.")
            }
            if edge.fromNode == edge.toNode {
                throw LuttyError.message("Workflow graphs cannot contain cycles.")
            }
            guard edge.toPort == .in else {
                throw LuttyError.message("Workflow edges must connect into an 'in' port.")
            }
            guard !destination.isInput else {
                throw LuttyError.message("The Input node cannot have incoming connections.")
            }
            guard source.allowedOutgoingPorts.contains(edge.fromPort) else {
                throw LuttyError.message("Invalid outgoing port '\(edge.fromPort.rawToken)' for node '\(source.displayTitle)'.")
            }
            let wireKey = WireKey(
                fromNode: edge.fromNode,
                fromPort: edge.fromPort,
                toNode: edge.toNode,
                toPort: edge.toPort
            )
            guard seenWires.insert(wireKey).inserted else {
                throw LuttyError.message("Workflow graph contains a duplicate connection.")
            }
            let portKey = PortKey(nodeID: edge.fromNode, port: edge.fromPort)
            guard outgoingPortsUsed.insert(portKey).inserted else {
                throw LuttyError.message("Each node output port can connect to at most one downstream node.")
            }
            incomingCounts[edge.toNode, default: 0] += 1
            if !destination.allowsMultipleIncomingEdges && incomingCounts[edge.toNode, default: 0] > 1 {
                throw LuttyError.message("Only Merge nodes can accept multiple incoming connections.")
            }
            adjacency[edge.fromNode, default: []].append(edge.toNode)
        }

        // Acyclic check across ALL nodes (including disconnected subgraphs) via Kahn's algorithm.
        var inDegree = incomingCounts
        var queue = nodes.map(\.id).filter { inDegree[$0, default: 0] == 0 }
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for neighbor in adjacency[current, default: []] {
                let next = inDegree[neighbor, default: 0] - 1
                inDegree[neighbor] = next
                if next == 0 {
                    queue.append(neighbor)
                }
            }
        }
        guard head == nodes.count else {
            throw LuttyError.message("Workflow graphs cannot contain cycles.")
        }
    }

    public func topologicalOrder() throws -> [WorkflowNode] {
        try validate()
        let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var inDegree: [UUID: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        var adjacency: [UUID: [UUID]] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, []) })

        for edge in edges {
            inDegree[edge.toNode, default: 0] += 1
            adjacency[edge.fromNode, default: []].append(edge.toNode)
        }

        func precedes(_ lhs: UUID, _ rhs: UUID) -> Bool {
            guard let a = nodesByID[lhs], let b = nodesByID[rhs] else { return lhs.uuidString < rhs.uuidString }
            if a.position.x != b.position.x { return a.position.x < b.position.x }
            if a.position.y != b.position.y { return a.position.y < b.position.y }
            return a.id.uuidString < b.id.uuidString
        }

        var ready = nodes.map(\.id).filter { inDegree[$0, default: 0] == 0 }
        ready.sort(by: precedes)

        var ordered: [WorkflowNode] = []
        ordered.reserveCapacity(nodes.count)

        while !ready.isEmpty {
            let current = ready.removeFirst()
            if let node = nodesByID[current] {
                ordered.append(node)
            }
            for neighbor in adjacency[current, default: []] {
                let next = inDegree[neighbor, default: 0] - 1
                inDegree[neighbor] = next
                if next == 0 {
                    ready.append(neighbor)
                    ready.sort(by: precedes)
                }
            }
        }

        guard ordered.count == nodes.count else {
            throw LuttyError.message("Workflow graphs cannot contain cycles.")
        }
        return ordered
    }

    // MARK: - Pure Atomic Mutations

    public mutating func addNode(_ node: WorkflowNode) throws {
        var copy = self
        copy.nodes.append(node)
        try copy.validate()
        self = copy
    }

    public mutating func connect(
        from: UUID,
        port: WorkflowPort,
        to: UUID,
        replaceExistingFromPort: Bool = true
    ) throws {
        var copy = self
        if replaceExistingFromPort {
            copy.edges.removeAll { $0.fromNode == from && $0.fromPort == port }
        }
        copy.edges.append(WorkflowEdge(fromNode: from, fromPort: port, toNode: to, toPort: .in))
        try copy.validate()
        self = copy
    }

    public mutating func disconnect(edgeID: UUID) {
        edges.removeAll { $0.id == edgeID }
    }

    public mutating func insertNode(
        _ node: WorkflowNode,
        ontoEdge edgeID: UUID,
        preferredOutputPort: WorkflowPort? = nil
    ) throws {
        guard let edgeIndex = edges.firstIndex(where: { $0.id == edgeID }) else {
            throw LuttyError.message("The connection to insert onto does not exist.")
        }
        guard !node.isInput else {
            throw LuttyError.message("Cannot insert an Input node onto an existing connection.")
        }
        let targetEdge = edges[edgeIndex]
        let outPort = preferredOutputPort ?? node.primaryOutgoingPort
        guard node.allowedOutgoingPorts.contains(outPort) else {
            throw LuttyError.message("Invalid outgoing port '\(outPort.rawToken)' for inserted node.")
        }

        var copy = self
        copy.nodes.append(node)
        copy.edges.remove(at: edgeIndex)
        copy.edges.append(WorkflowEdge(
            fromNode: targetEdge.fromNode,
            fromPort: targetEdge.fromPort,
            toNode: node.id,
            toPort: .in
        ))
        copy.edges.append(WorkflowEdge(
            fromNode: node.id,
            fromPort: outPort,
            toNode: targetEdge.toNode,
            toPort: .in
        ))
        try copy.validate()
        self = copy
    }

    public mutating func spliceExistingNode(
        _ nodeID: UUID,
        ontoEdge edgeID: UUID,
        preferredOutputPort: WorkflowPort? = nil
    ) throws {
        guard let node = node(id: nodeID) else {
            throw LuttyError.message("The node to splice does not exist.")
        }
        guard !node.isInput else {
            throw LuttyError.message("Cannot splice the Input node onto an existing connection.")
        }
        guard let targetEdge = edges.first(where: { $0.id == edgeID }) else {
            throw LuttyError.message("The connection to splice onto does not exist.")
        }
        guard targetEdge.fromNode != nodeID && targetEdge.toNode != nodeID else {
            throw LuttyError.message("Cannot splice a node onto one of its own connections.")
        }

        let outPort = preferredOutputPort ?? node.primaryOutgoingPort
        guard node.allowedOutgoingPorts.contains(outPort) else {
            throw LuttyError.message("Invalid outgoing port '\(outPort.rawToken)' for spliced node.")
        }

        var copy = self
        let incoming = copy.edges.filter { $0.toNode == nodeID }
        let detachedOutgoing = copy.edges.first { $0.fromNode == nodeID && $0.fromPort == outPort }

        // Detach the target edge, all incoming edges to `nodeID`, and the outgoing edge on `outPort`.
        // Non-`outPort` outgoing branch edges (e.g., an If/Else node's false branch) stay attached
        // so relocating onto one of its own branch descendants is rejected as a cycle by `validate()`.
        copy.edges.removeAll { edge in
            edge.id == edgeID
                || edge.toNode == nodeID
                || (edge.fromNode == nodeID && edge.fromPort == outPort)
        }

        // Splice `nodeID` onto `targetEdge`.
        copy.edges.append(WorkflowEdge(
            fromNode: targetEdge.fromNode,
            fromPort: targetEdge.fromPort,
            toNode: nodeID,
            toPort: .in
        ))
        copy.edges.append(WorkflowEdge(
            fromNode: nodeID,
            fromPort: outPort,
            toNode: targetEdge.toNode,
            toPort: .in
        ))

        // Heal `nodeID`'s previous incoming -> outgoing connection when compatible.
        if !incoming.isEmpty,
           let detachedOutgoing,
           let downstream = copy.nodes.first(where: { $0.id == detachedOutgoing.toNode }) {
            let existingDownstreamIncoming = copy.edges.count(where: { $0.toNode == downstream.id })
            let canConnectAll = downstream.allowsMultipleIncomingEdges
                || (incoming.count == 1 && existingDownstreamIncoming == 0)
            if canConnectAll {
                for inc in incoming {
                    let portAlreadyUsed = copy.edges.contains {
                        $0.fromNode == inc.fromNode && $0.fromPort == inc.fromPort
                    }
                    let duplicate = copy.edges.contains {
                        $0.fromNode == inc.fromNode && $0.fromPort == inc.fromPort &&
                        $0.toNode == downstream.id && $0.toPort == .in
                    }
                    if !portAlreadyUsed && !duplicate {
                        copy.edges.append(WorkflowEdge(
                            fromNode: inc.fromNode,
                            fromPort: inc.fromPort,
                            toNode: downstream.id,
                            toPort: .in
                        ))
                    }
                }
            }
        }

        try copy.validate()
        self = copy
    }

    public mutating func updateNode(_ updated: WorkflowNode) throws {
        guard let index = nodes.firstIndex(where: { $0.id == updated.id }) else {
            throw LuttyError.message("The node to update does not exist.")
        }
        var copy = self
        copy.nodes[index] = updated
        try copy.validate()
        self = copy
    }

    public mutating func updateSwitchCases(nodeID: UUID, cases: [WorkflowRouteCase]) throws {
        guard let index = nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LuttyError.message("The switch node to update does not exist.")
        }
        guard case .switchRoute(let oldCases) = nodes[index].kind else {
            throw LuttyError.message("The node to update is not a Switch node.")
        }

        var newIndexByID: [UUID: Int] = [:]
        newIndexByID.reserveCapacity(cases.count)
        for (newIdx, routeCase) in cases.enumerated() {
            guard newIndexByID[routeCase.id] == nil else {
                throw LuttyError.message("Switch cases must have distinct identifiers.")
            }
            newIndexByID[routeCase.id] = newIdx
        }

        var copy = self
        var remappedEdges: [WorkflowEdge] = []
        remappedEdges.reserveCapacity(copy.edges.count)
        for var edge in copy.edges {
            if edge.fromNode == nodeID, case .route(let oldIdx) = edge.fromPort {
                if oldCases.indices.contains(oldIdx), let newIdx = newIndexByID[oldCases[oldIdx].id] {
                    edge.fromPort = .route(newIdx)
                    remappedEdges.append(edge)
                }
            } else {
                remappedEdges.append(edge)
            }
        }
        copy.edges = remappedEdges
        copy.nodes[index].kind = .switchRoute(cases)
        try copy.validate()
        self = copy
    }

    public mutating func moveNode(_ nodeID: UUID, to position: WorkflowPoint) throws {
        guard let index = nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LuttyError.message("The node to move does not exist.")
        }
        guard position.isFinite else {
            throw LuttyError.message("Workflow node coordinates must be finite.")
        }
        var copy = self
        copy.nodes[index].position = position
        try copy.validate()
        self = copy
    }

    public mutating func deleteNode(_ nodeID: UUID, healConnections: Bool = true) throws {
        guard let nodeIndex = nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LuttyError.message("The node to delete does not exist.")
        }
        let removedNode = nodes[nodeIndex]
        guard !removedNode.isInput else {
            throw LuttyError.message("The Input node cannot be deleted.")
        }

        var copy = self
        let incoming = copy.edges.filter { $0.toNode == nodeID }
        let outgoing = copy.edges.filter { $0.fromNode == nodeID }
        copy.nodes.remove(at: nodeIndex)
        copy.edges.removeAll { $0.fromNode == nodeID || $0.toNode == nodeID }

        if healConnections, !incoming.isEmpty, !outgoing.isEmpty {
            let primaryOut = outgoing.first(where: { $0.fromPort == removedNode.primaryOutgoingPort })
                ?? outgoing.min(by: { $0.fromPort.sortPriority < $1.fromPort.sortPriority })
            if let primaryOut, let downstream = copy.nodes.first(where: { $0.id == primaryOut.toNode }) {
                let existingDownstreamIncoming = copy.edges.count(where: { $0.toNode == downstream.id })
                let canConnectAll = downstream.allowsMultipleIncomingEdges
                    || (incoming.count == 1 && existingDownstreamIncoming == 0)
                if canConnectAll {
                    for inc in incoming {
                        let duplicate = copy.edges.contains {
                            $0.fromNode == inc.fromNode && $0.fromPort == inc.fromPort &&
                            $0.toNode == downstream.id && $0.toPort == .in
                        }
                        if !duplicate {
                            copy.edges.append(WorkflowEdge(
                                fromNode: inc.fromNode,
                                fromPort: inc.fromPort,
                                toNode: downstream.id,
                                toPort: .in
                            ))
                        }
                    }
                }
            }
        }

        try copy.validate()
        self = copy
    }

    public mutating func setEnabled(_ enabled: Bool, forNode nodeID: UUID) throws {
        guard let index = nodes.firstIndex(where: { $0.id == nodeID }) else {
            throw LuttyError.message("The node to update does not exist.")
        }
        guard !nodes[index].isInput || enabled else {
            throw LuttyError.message("The Input node cannot be disabled.")
        }
        var copy = self
        copy.nodes[index].enabled = enabled
        try copy.validate()
        self = copy
    }

    @discardableResult
    public mutating func duplicateNode(
        _ nodeID: UUID,
        offset: WorkflowPoint = WorkflowPoint(x: 40, y: 40)
    ) throws -> WorkflowNode {
        guard let original = nodes.first(where: { $0.id == nodeID }) else {
            throw LuttyError.message("The node to duplicate does not exist.")
        }
        guard !original.isInput else {
            throw LuttyError.message("The Input node cannot be duplicated.")
        }
        guard offset.isFinite else {
            throw LuttyError.message("Node duplication offset must be finite.")
        }

        let clonedKind: WorkflowNode.Kind = switch original.kind {
        case .step(let step):
            .step(step.withID(UUID()))
        case .switchRoute(let cases):
            .switchRoute(cases.map { WorkflowRouteCase(id: UUID(), label: $0.label, condition: $0.condition) })
        default:
            original.kind
        }

        let duplicate = WorkflowNode(
            id: UUID(),
            kind: clonedKind,
            title: original.title,
            enabled: original.enabled,
            position: WorkflowPoint(x: original.position.x + offset.x, y: original.position.y + offset.y)
        )
        var copy = self
        copy.nodes.append(duplicate)
        try copy.validate()
        self = copy
        return duplicate
    }

    public mutating func tidyLayout(
        horizontalSpacing: Double = 260,
        verticalSpacing: Double = 140
    ) {
        guard horizontalSpacing.isFinite, horizontalSpacing > 0,
              verticalSpacing.isFinite, verticalSpacing > 0,
              let ordered = try? topologicalOrder() else { return }

        var rank: [UUID: Int] = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, 0) })
        var outgoingByNode: [UUID: [WorkflowEdge]] = [:]
        var incomingByNode: [UUID: [WorkflowEdge]] = [:]
        for edge in edges {
            outgoingByNode[edge.fromNode, default: []].append(edge)
            incomingByNode[edge.toNode, default: []].append(edge)
        }

        for node in ordered {
            let currentRank = rank[node.id, default: 0]
            for edge in outgoingByNode[node.id, default: []] {
                rank[edge.toNode] = max(rank[edge.toNode, default: 0], currentRank + 1)
            }
        }

        let maxRank = rank.values.max() ?? 0
        var columns: [[WorkflowNode]] = Array(repeating: [], count: maxRank + 1)
        for node in ordered {
            columns[rank[node.id, default: 0]].append(node)
        }

        var assignedY: [UUID: Double] = [:]
        var newPositions: [UUID: WorkflowPoint] = [:]
        newPositions.reserveCapacity(nodes.count)

        for col in 0...maxRank {
            var bucket = columns[col]
            bucket.sort { lhs, rhs in
                let lhsKey = layoutRowKey(for: lhs, incoming: incomingByNode[lhs.id, default: []], assignedY: assignedY)
                let rhsKey = layoutRowKey(for: rhs, incoming: incomingByNode[rhs.id, default: []], assignedY: assignedY)
                if lhsKey.isRootGroup != rhsKey.isRootGroup { return lhsKey.isRootGroup < rhsKey.isRootGroup }
                if lhsKey.meanParentY != rhsKey.meanParentY { return lhsKey.meanParentY < rhsKey.meanParentY }
                if lhsKey.minPortPriority != rhsKey.minPortPriority { return lhsKey.minPortPriority < rhsKey.minPortPriority }
                return lhs.id.uuidString < rhs.id.uuidString
            }

            for (rowIndex, node) in bucket.enumerated() {
                let y = Double(rowIndex) * verticalSpacing
                let x = Double(col) * horizontalSpacing
                assignedY[node.id] = y
                newPositions[node.id] = WorkflowPoint(x: x, y: y)
            }
        }

        for index in nodes.indices {
            if let pos = newPositions[nodes[index].id] {
                nodes[index].position = pos
            }
        }
    }

    private func layoutRowKey(
        for node: WorkflowNode,
        incoming: [WorkflowEdge],
        assignedY: [UUID: Double]
    ) -> (isRootGroup: Int, meanParentY: Double, minPortPriority: Int) {
        if node.isInput {
            return (0, 0, 0)
        }
        guard !incoming.isEmpty else {
            return (2, node.position.y, 0)
        }
        let parentYs = incoming.map { assignedY[$0.fromNode] ?? 0 }
        let meanY = parentYs.reduce(0, +) / Double(parentYs.count)
        let minPort = incoming.map(\.fromPort.sortPriority).min() ?? 0
        return (1, meanY, minPort)
    }

    // MARK: - Linear Interoperability

    private static func deterministicUUID(_ seed: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("lutty.workflow.linear:\(seed)".utf8)))
        var bytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        // Set RFC-4122 version 5 and variant 1 bits.
        bytes.6 = (bytes.6 & 0x0F) | 0x50
        bytes.8 = (bytes.8 & 0x3F) | 0x80
        return UUID(uuid: bytes)
    }

    public static func fromLinear(
        steps: [AutomationStep],
        unify: [AutomationUnifyStep] = [],
        audioMatch: [AutomationAudioMatchStep] = [],
        composite: [AutomationCompositeStep] = []
    ) -> WorkflowGraph {
        let horizontalSpacing = 260.0
        var nodes: [WorkflowNode] = []
        var edges: [WorkflowEdge] = []

        let input = WorkflowNode(id: deterministicUUID("input"), kind: .input, position: WorkflowPoint(x: 0, y: 0))
        nodes.append(input)
        var previousID = input.id

        func appendNode(id: UUID, _ kind: WorkflowNode.Kind, title: String? = nil) {
            let x = Double(nodes.count) * horizontalSpacing
            let node = WorkflowNode(id: id, kind: kind, title: title, enabled: true, position: WorkflowPoint(x: x, y: 0))
            nodes.append(node)
            let edgeID = deterministicUUID("edge:\(previousID.uuidString):\(WorkflowPort.out.rawToken):\(node.id.uuidString)")
            edges.append(WorkflowEdge(id: edgeID, fromNode: previousID, fromPort: .out, toNode: node.id, toPort: .in))
            previousID = node.id
        }

        for step in steps {
            appendNode(id: deterministicUUID("step:\(step.id.uuidString)"), .step(step))
        }
        if !audioMatch.isEmpty {
            appendNode(id: deterministicUUID("audioMatch"), .audioMatch)
        }
        if !unify.isEmpty {
            appendNode(id: deterministicUUID("unify"), .unify)
        }
        if !composite.isEmpty {
            appendNode(id: deterministicUUID("composite"), .composite)
        }

        return WorkflowGraph(nodes: nodes, edges: edges)
    }

    /// Returns ordered `[AutomationStep]` iff this graph is a single enabled linear chain from `.input`
    /// containing only `.input`, `.step`, and optional trailing `.audioMatch` / `.unify` / `.composite`,
    /// with no conditionals, filters, merges, export targets, disabled nodes, or unreachable nodes.
    public func linearEquivalence() -> [AutomationStep]? {
        guard (try? validate()) != nil else { return nil }
        guard nodes.allSatisfy(\.enabled) else { return nil }
        guard edges.count == nodes.count - 1 else { return nil }

        let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let outgoingByNode = Dictionary(grouping: edges, by: \.fromNode)

        guard let input = inputNode else { return nil }
        var visited: Set<UUID> = [input.id]
        var currentID = input.id
        var steps: [AutomationStep] = []
        var seenTrailingSetNode = false

        while true {
            let outgoing = outgoingByNode[currentID] ?? []
            if outgoing.isEmpty { break }
            guard outgoing.count == 1, let edge = outgoing.first, edge.fromPort == .out else {
                return nil
            }
            guard visited.insert(edge.toNode).inserted, let nextNode = nodesByID[edge.toNode] else {
                return nil
            }
            switch nextNode.kind {
            case .step(let step):
                guard !seenTrailingSetNode else { return nil }
                steps.append(step)
            case .audioMatch, .unify, .composite:
                seenTrailingSetNode = true
            case .input, .ifElse, .switchRoute, .filter, .merge, .exportPreset:
                return nil
            }
            currentID = nextNode.id
        }

        guard visited.count == nodes.count else { return nil }
        return steps
    }

    public var allSteps: [AutomationStep] {
        let ordered = (try? topologicalOrder()) ?? nodes
        return ordered.compactMap { node in
            if case .step(let step) = node.kind { return step }
            return nil
        }
    }

    public var requiresGraphStorage: Bool {
        linearEquivalence() == nil
    }

    // MARK: - Sentence Parity, Branch Summaries & Batch Consequence (`UX-241`, `UX-242`)

    /// Maps every conditional / routing node ID to its shared Core plain-English sentence (`UX-241`),
    /// for parity across the inspector, canvas cards, and CLI `automation graph inspect`.
    public var nodeSentenceSummaries: [UUID: String] {
        var summaries: [UUID: String] = [:]
        for node in nodes {
            switch node.kind {
            case .ifElse(let condition):
                summaries[node.id] = condition.sentence
            case .filter(let condition):
                summaries[node.id] = "Keep if \(condition.sentence)"
            case .switchRoute(let cases):
                let parts = cases.map(\.portSummary) + ["Else"]
                summaries[node.id] = parts.joined(separator: " · ")
            default:
                break
            }
        }
        return summaries
    }

    /// Live branch flow summary stamped on branch nodes during/after Preview Flow (`UX-242`),
    /// e.g. `"12 in → True 7 · False 5"`.
    public func branchDryRunSummary(for node: WorkflowNode, in report: WorkflowDryRunReport) -> String? {
        guard let inCount = report.nodeCounts[node.id] else { return nil }
        switch node.kind {
        case .ifElse:
            let counts = report.portCounts[node.id] ?? [:]
            let t = counts[WorkflowPort.trueBranch.rawToken] ?? 0
            let f = counts[WorkflowPort.falseBranch.rawToken] ?? 0
            return "\(inCount) in → True \(t) · False \(f)"
        case .switchRoute(let cases):
            let counts = report.portCounts[node.id] ?? [:]
            var parts: [String] = []
            for (idx, routeCase) in cases.enumerated() {
                let c = counts[WorkflowPort.route(idx).rawToken] ?? 0
                if c > 0 || cases.count <= 2 {
                    parts.append("\(routeCase.portSummary) \(c)")
                }
            }
            let elseCount = counts[WorkflowPort.elseBranch.rawToken] ?? 0
            if elseCount > 0 || parts.isEmpty {
                parts.append("Else \(elseCount)")
            }
            return "\(inCount) in → \(parts.joined(separator: " · "))"
        case .filter:
            let kept = report.portCounts[node.id]?[WorkflowPort.out.rawToken] ?? 0
            let dropped = max(0, inCount - kept)
            return "\(inCount) in → \(kept) kept · \(dropped) stopped"
        default:
            return nil
        }
    }

    /// Formats the `UX-242` / `UX-096` Batch consequence line for a branched workflow from its dry-run report,
    /// e.g. `"Apply 'Sort by Shape' to 12: Portrait (7) → Reel · Landscape (5) → YouTube 4K"`.
    public func batchBranchConsequenceSummary(
        workflowName: String,
        report: WorkflowDryRunReport,
        presetTitle: (String) -> String = { $0 }
    ) -> String? {
        guard report.totalItems > 0 else { return nil }
        let ordered = (try? topologicalOrder()) ?? nodes
        guard let primaryBranch = ordered.first(where: { node in
            guard node.enabled, let counts = report.portCounts[node.id], !counts.isEmpty else { return false }
            switch node.kind {
            case .ifElse, .switchRoute: return true
            default: return false
            }
        }) else {
            return nil
        }

        let countsByPort = report.portCounts[primaryBranch.id] ?? [:]
        let itemsByPort = report.portItems[primaryBranch.id] ?? [:]
        let tracesByFile = Dictionary(report.itemTraces.map { ($0.file, $0) }, uniquingKeysWith: { first, _ in first })

        var branchParts: [String] = []
        for port in primaryBranch.allowedOutgoingPorts {
            let count = countsByPort[port.rawToken] ?? 0
            guard count > 0 else { continue }
            let label = primaryBranch.portDisplayLabel(for: port)
            let files = itemsByPort[port.rawToken] ?? []
            var exportLabels: [String] = []
            for file in files {
                if let trace = tracesByFile[file] {
                    for target in trace.exportTargets {
                        let resolved = presetTitle(target.presetID)
                        if !exportLabels.contains(resolved) {
                            exportLabels.append(resolved)
                        }
                    }
                }
            }
            if exportLabels.isEmpty {
                for presetID in downstreamExportPresetIDs(from: primaryBranch.id, port: port) {
                    let resolved = presetTitle(presetID)
                    if !exportLabels.contains(resolved) {
                        exportLabels.append(resolved)
                    }
                }
            }
            if exportLabels.isEmpty {
                branchParts.append("\(label) (\(count))")
            } else {
                branchParts.append("\(label) (\(count)) → \(exportLabels.joined(separator: " + "))")
            }
        }
        guard !branchParts.isEmpty else { return nil }
        let trimmedName = workflowName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "Workflow" : trimmedName
        return "Apply '\(displayName)' to \(report.totalItems): \(branchParts.joined(separator: " · "))"
    }

    private func downstreamExportPresetIDs(from startNodeID: UUID, port: WorkflowPort) -> [String] {
        let nodesByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let outgoingByNode = Dictionary(grouping: edges, by: \.fromNode)
        var queue = edges
            .filter { $0.fromNode == startNodeID && $0.fromPort == port }
            .map(\.toNode)
        var visited: Set<UUID> = []
        var presets: [String] = []
        var head = 0
        while head < queue.count {
            let currentID = queue[head]
            head += 1
            guard visited.insert(currentID).inserted, let node = nodesByID[currentID] else { continue }
            if node.enabled, case .exportPreset(let target) = node.kind {
                if !presets.contains(target.presetID) {
                    presets.append(target.presetID)
                }
            }
            if case .merge = node.kind {
                // Do not attribute shared post-merge exports exclusively to one branch if branch already had its own.
                if !presets.isEmpty { continue }
            }
            for edge in outgoingByNode[currentID] ?? [] {
                queue.append(edge.toNode)
            }
        }
        return presets
    }

    // MARK: - Curated Starter Branching Templates

    public static func starterTemplates() -> [AutomationWorkflow] {
        var templates: [AutomationWorkflow] = []

        // 1. Portrait → Reel / Landscape → YouTube
        do {
            var reelGrade = Grade()
            reelGrade.crop = .vertical
            let reelStep = try AutomationStep.capture(before: Grade(), after: reelGrade, title: "Portrait Reel Crop")!

            let input = WorkflowNode(kind: .input)
            let branch = WorkflowNode(
                kind: .ifElse(.all([
                    .predicate(.orientation(.equals, .portrait)),
                    .predicate(.duration(.lt(60))),
                ])),
                title: "Short Portrait Video?"
            )
            let cropNode = WorkflowNode(kind: .step(reelStep))
            let reelExport = WorkflowNode(
                kind: .exportPreset(WorkflowExportTarget(presetID: "instagram-reel", kind: .video)),
                title: "Export Reel"
            )
            let youtubeExport = WorkflowNode(
                kind: .exportPreset(WorkflowExportTarget(presetID: "youtube-4k", kind: .video)),
                title: "Export YouTube 4K"
            )

            var graph = WorkflowGraph(
                nodes: [input, branch, cropNode, reelExport, youtubeExport],
                edges: [
                    WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                    WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: cropNode.id),
                    WorkflowEdge(fromNode: cropNode.id, fromPort: .out, toNode: reelExport.id),
                    WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: youtubeExport.id),
                ]
            )
            graph.tidyLayout()
            templates.append(AutomationWorkflow(
                name: "Portrait → Reel / Landscape → YouTube",
                graph: graph
            ))
        } catch {}

        // 2. RAW Archival Master + JPEG Web
        do {
            var rawGrade = Grade()
            rawGrade.input = .cameraRaw
            let rawStep = try AutomationStep.capture(before: Grade(), after: rawGrade, title: "RAW Scene Develop")!

            let input = WorkflowNode(kind: .input)
            let branch = WorkflowNode(
                kind: .ifElse(.predicate(.isRAW(true))),
                title: "Is Camera RAW?"
            )
            let developNode = WorkflowNode(kind: .step(rawStep))
            let archivalExport = WorkflowNode(
                kind: .exportPreset(WorkflowExportTarget(presetID: "high-def-image", kind: .photo, includeLocation: false)),
                title: "Export Archival Master"
            )
            let mergeNode = WorkflowNode(kind: .merge, title: "Join for Web")
            let webExport = WorkflowNode(
                kind: .exportPreset(WorkflowExportTarget(presetID: "whatsapp", kind: .photo)),
                title: "Export JPEG Web"
            )

            var graph = WorkflowGraph(
                nodes: [input, branch, developNode, archivalExport, mergeNode, webExport],
                edges: [
                    WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                    WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: developNode.id),
                    WorkflowEdge(fromNode: developNode.id, fromPort: .out, toNode: archivalExport.id),
                    WorkflowEdge(fromNode: archivalExport.id, fromPort: .out, toNode: mergeNode.id),
                    WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: mergeNode.id),
                    WorkflowEdge(fromNode: mergeNode.id, fromPort: .out, toNode: webExport.id),
                ]
            )
            graph.tidyLayout()
            templates.append(AutomationWorkflow(
                name: "RAW Archival Master + JPEG Web",
                graph: graph
            ))
        } catch {}

        // 3. Skip Rejects & Denoise Low-Light Clips
        do {
            var denoiseGrade = Grade()
            denoiseGrade.picture.noiseReduction = 0.45
            let denoiseStep = try AutomationStep.capture(before: Grade(), after: denoiseGrade, title: "Low-Light Denoise")!

            let input = WorkflowNode(kind: .input)
            let filterNode = WorkflowNode(
                kind: .filter(.not(.predicate(.cullMark(.equals, [.reject])))),
                title: "Skip Rejects"
            )
            let branch = WorkflowNode(
                kind: .ifElse(.any([
                    .predicate(.iso(.gte(3200))),
                    .all([
                        .predicate(.mediaKind(.equals, .video)),
                        .predicate(.hasAudio(true)),
                    ]),
                ])),
                title: "High ISO or Video w/ Audio?"
            )
            let denoiseNode = WorkflowNode(kind: .step(denoiseStep))
            let mergeNode = WorkflowNode(kind: .merge)

            var graph = WorkflowGraph(
                nodes: [input, filterNode, branch, denoiseNode, mergeNode],
                edges: [
                    WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: filterNode.id),
                    WorkflowEdge(fromNode: filterNode.id, fromPort: .out, toNode: branch.id),
                    WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: denoiseNode.id),
                    WorkflowEdge(fromNode: denoiseNode.id, fromPort: .out, toNode: mergeNode.id),
                    WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: mergeNode.id),
                ]
            )
            graph.tidyLayout()
            templates.append(AutomationWorkflow(
                name: "Skip Rejects & Denoise Low-Light Clips",
                graph: graph
            ))
        } catch {}

        return templates
    }
}

// MARK: - Dry-Run Flow Cache & Stale Invalidation (`UX-242`)

/// Pure state container tracking `Preview Flow` dry-run results, incremental partial counts,
/// and stale invalidation whenever the workflow graph is mutated after a dry run (`UX-242`).
public struct WorkflowDryRunState: Equatable, Sendable {
    public private(set) var workflowID: UUID?
    public private(set) var evaluatedGraph: WorkflowGraph?
    public private(set) var report: WorkflowDryRunReport?
    public private(set) var targetCount: Int
    public private(set) var processedCount: Int
    public private(set) var isRunning: Bool
    public private(set) var isStale: Bool

    public init(
        workflowID: UUID? = nil,
        evaluatedGraph: WorkflowGraph? = nil,
        report: WorkflowDryRunReport? = nil,
        targetCount: Int = 0,
        processedCount: Int = 0,
        isRunning: Bool = false,
        isStale: Bool = false
    ) {
        self.workflowID = workflowID
        self.evaluatedGraph = evaluatedGraph
        self.report = report
        self.targetCount = max(0, targetCount)
        self.processedCount = max(0, processedCount)
        self.isRunning = isRunning
        self.isStale = isStale
    }

    public mutating func begin(workflowID: UUID, graph: WorkflowGraph? = nil, targetCount: Int) {
        self.workflowID = workflowID
        self.evaluatedGraph = graph
        self.report = nil
        self.targetCount = max(0, targetCount)
        self.processedCount = 0
        self.isRunning = true
        self.isStale = false
    }

    public mutating func updateProgress(workflowID: UUID, report: WorkflowDryRunReport) {
        guard self.workflowID == workflowID else { return }
        self.report = report
        self.processedCount = min(max(report.totalItems, processedCount), max(targetCount, report.totalItems))
    }

    public mutating func finish(workflowID: UUID, report: WorkflowDryRunReport?) {
        if let report {
            guard self.workflowID == workflowID else { return }
            self.report = report
            self.processedCount = report.totalItems
            self.isRunning = false
            self.isStale = false
        } else {
            clear()
        }
    }

    /// Marks existing counts stale (preserving them dimmed for `"Preview again"`) when the graph mutates.
    /// If `updatedGraph` equals `evaluatedGraph` (for example after undoing back to the evaluated graph),
    /// the counts become fresh again.
    public mutating func invalidateIfGraphChanged(workflowID: UUID, updatedGraph: WorkflowGraph? = nil) {
        guard self.workflowID == workflowID else { return }
        if isRunning {
            isRunning = false
            if report != nil {
                isStale = true
            }
            return
        }
        guard report != nil else { return }
        if let updatedGraph, let evaluatedGraph, updatedGraph == evaluatedGraph {
            isStale = false
        } else {
            isStale = true
        }
    }

    public mutating func clear() {
        workflowID = nil
        evaluatedGraph = nil
        report = nil
        targetCount = 0
        processedCount = 0
        isRunning = false
        isStale = false
    }

    /// Non-blocking progress notice shown while uncached metadata is still scanning (`UX-241`, `UX-242`).
    public var partialScanNotice: String? {
        guard isRunning, targetCount > 0 else { return nil }
        return "Reading \(targetCount) \(targetCount == 1 ? "file" : "files")… counts are partial"
    }
}
