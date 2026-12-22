import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

/// The step Lutty records when `change` is made to an untouched file.
func recordedStep(_ title: String, _ change: (inout Grade) -> Void) throws -> AutomationStep {
    var after = Grade()
    change(&after)
    return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
}

extension WorkflowNode {
    static func step(_ title: String, _ change: (inout Grade) -> Void) throws -> WorkflowNode {
        WorkflowNode(kind: .step(try recordedStep(title, change)))
    }

    static func export(_ preset: String, _ kind: WorkflowExportTarget.MediaScope = .photo) -> WorkflowNode {
        WorkflowNode(kind: .exportPreset(.init(presetID: preset, kind: kind)))
    }

    static func ifElse(_ predicate: WorkflowPredicate) -> WorkflowNode {
        WorkflowNode(kind: .ifElse(.predicate(predicate)))
    }
}

extension WorkflowEdge {
    /// A wire from one node to the next, out of `port`.
    init(_ from: WorkflowNode, _ port: WorkflowPort = .out, to: WorkflowNode) {
        self.init(fromNode: from.id, fromPort: port, toNode: to.id)
    }
}

extension WorkflowGraph {
    /// The nodes wired one after the other.
    static func chain(_ nodes: WorkflowNode...) -> WorkflowGraph {
        WorkflowGraph(nodes: nodes, edges: zip(nodes, nodes.dropFirst()).map { WorkflowEdge($0, to: $1) })
    }

    /// Where the wire out of `port` leads.
    func destination(of node: WorkflowNode, _ port: WorkflowPort) -> UUID? {
        edges.first { $0.fromNode == node.id && $0.fromPort == port }?.toNode
    }
}
