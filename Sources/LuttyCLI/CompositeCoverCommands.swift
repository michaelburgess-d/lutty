import Foundation
import LuttyComposite
import LuttyWorkflow

extension CompositeCommands {
    static func setCovers(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let (project, url) = try loadProject(at: command.arguments[0])
        let file = URL(fileURLWithPath: WorkspaceState.path(command.arguments[1]))
        var updated = project
        updated.covers = try JSONDecoder().decode([CompositeCover].self, from: Data(contentsOf: file))
        try updated.validate()
        var response: [String: Any] = ["path": url.path]
        if let id = command["track"] {
            guard let index = updated.covers.firstIndex(where: { $0.id == id }),
                  let source = project.source(forID: updated.covers[index].sourceID) else {
                throw CLIError.usage("Unknown cover ID.")
            }
            let cover = updated.covers[index]
            let start = try command["from"].map { try command.number($0, in: cover.start...cover.end, label: "from") }
            let directory = effectiveBaseDirectory(for: project, projectURL: url)
            let result = try await cover.tracked(url: source.resolvedURL(relativeTo: directory), from: start ?? cover.start)
            updated.covers[index] = result.cover
            response["reviewFrom"] = result.reviewFrom
            try updated.validate()
        } else if command["from"] != nil {
            throw CLIError.usage("--from requires --track ID.")
        }
        response["covers"] = try json(updated.covers)
        if let path = command["emit-workflow"] {
            response["workflowPath"] = try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: "Remove Regions", change: .covers(updated.covers)), to: path)
        }
        let recorded = try await saveCompositeEdit(command, label: "Remove Regions", before: project,
                                                   after: updated, to: url, workspace: workspace)
        if workspace != nil { response["historyRecorded"] = recorded }
        return response
    }
}
