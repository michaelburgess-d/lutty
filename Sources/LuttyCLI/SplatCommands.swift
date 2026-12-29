import Foundation
import LuttyProject

enum SplatCommands {
    static let commands: [Command] = [
        .init("spatial splat-export MESH.glb CLOUD.splat OUTPUT", 3...3),
        .init("spatial splat-trial PHOTO", 1...1)
    ]

    static func run(_ command: Invocation, project: URL) async throws -> Any {
        let files = command.arguments.map { URL(fileURLWithPath: WorkspaceState.path($0)) }
        switch command.command.id {
        case "spatial splat-export":
            let cost = try SplatExperiment.export(mesh: files[0], splats: files[1], to: files[2])
            return ["output": files[2].path, "count": cost.count, "meshBytes": cost.meshBytes,
                    "splatBytes": cost.splatBytes, "websiteBytes": cost.websiteBytes,
                    "estimatedBufferBytes": cost.estimatedBufferBytes, "exportMilliseconds": cost.exportMilliseconds] as [String: Any]
        case "spatial splat-trial":
            return try JSONSerialization.jsonObject(with: JSONEncoder().encode(SplatExperiment.trial(photo: files[0])))
        default: throw CLIError.usage(command.command.usage)
        }
    }
}
