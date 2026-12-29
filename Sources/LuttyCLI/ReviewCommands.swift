import Foundation
import LuttyProject

enum ReviewCommands {
    static let commands: [Command] = [
        .init("spatial review-local SESSION", 1...1),
        .init("spatial review-export SESSION OUTPUT.json", 2...2),
        .init("spatial review-handoff SESSION OUTPUT.json VIEW... --consent", 3...18, flags: ["consent"])
    ]

    static func run(_ command: Invocation, project: URL) async throws -> Any {
        let args = command.arguments
        guard let id = UUID(uuidString: args[0]),
              let session = try SpatialStore.load(in: project).first(where: { $0.id == id }) else {
            throw CLIError.failed("E_NOT_FOUND", "Choose a session ID from spatial list.")
        }
        let action = command.command.id
        let output = args.count > 1 ? URL(fileURLWithPath: WorkspaceState.path(args[1])) : nil
        if let output { try Render.requireNewFile(output) }
        let handoff = action == "spatial review-handoff"
        let consent = command["consent"] != nil
        if handoff && !consent {
            throw CLIError.usage("Use --consent to save selected JPEG previews locally. Visible private details remain. Nothing is uploaded.")
        }
        let selected = try args.dropFirst(2).map { value in
            guard let id = UUID(uuidString: value) else { throw CLIError.usage("Choose view IDs from spatial inspect.") }
            return id
        }
        let task = Task<SceneReview?, Error> {
            if handoff, let output {
                try await SceneReview.handoff(session, selected: selected, consent: consent, to: output)
                return nil
            }
            let model = try session.artifactID.map { try SpatialStore.artifact($0, in: project) }
            let report = try await SceneReview.analyze(session, model: model)
            if let output { try report.save(to: output) }
            return report
        }
        let signals = CameraCommands.handleSignals { task.cancel() }
        defer { CameraCommands.stopHandling(signals) }
        do {
            let report = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            if let output { return ["output": output.path, "uploadedBytes": 0, "selectedPreviews": selected.count] as [String: Any] }
            return try json(report)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Review stopped. The session is unchanged.")
        }
    }
}
