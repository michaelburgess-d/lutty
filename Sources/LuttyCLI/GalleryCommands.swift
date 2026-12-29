import Foundation
import LuttyProject

enum GalleryCommands {
    static let commands: [Command] = [
        .init("spatial gallery-site FOLDER MODEL.glb... [--guide GUIDE.json]", 2...101, values: ["guide"]),
        .init("spatial gallery-zip OUTPUT.zip MODEL.glb... [--guide GUIDE.json]", 2...101, values: ["guide"]),
        .init("spatial gallery-png MODEL.usdz OUTPUT.png", 2...2),
        .init("spatial gallery-turntable MODEL.usdz OUTPUT.mov", 2...2)
    ]

    static func run(_ command: Invocation, project: URL) async throws -> Any {
        func url(_ path: String) -> URL { URL(fileURLWithPath: WorkspaceState.path(path)) }
        let args = command.arguments.map(url)
        let id = command.command.id
        switch id {
        case "spatial gallery-site", "spatial gallery-zip":
            let models = Array(args.dropFirst())
            try await GalleryExport.save(models: models, guide: command["guide"].map(url), to: args[0],
                                         zip: id == "spatial gallery-zip")
            return ["output": args[0].path, "models": models.count,
                    "privacy": "GLB contents and guide labels are included. Review textures and metadata before sharing."] as [String: Any]
        case "spatial gallery-png", "spatial gallery-turntable":
            try await GalleryExport.render(model: args[0], to: args[1], movie: id == "spatial gallery-turntable")
            return ["output": args[1].path]
        default:
            throw CLIError.usage(command.command.usage)
        }
    }
}
