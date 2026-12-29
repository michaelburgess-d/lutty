import Foundation
import LuttyProject

enum MeshCommands {
    static let commands: [Command] = [
        .init("spatial mesh-inspect MODEL", 1...1),
        .init("spatial mesh-export MODEL OUTPUT.glb|OUTPUT.html [--preset mobile|web|desktop|archive] [--lod 0|1|2] [--pivot original|centre|floor] [--scale N | --width-metres N] [--x DEGREES] [--y DEGREES] [--z DEGREES]",
              2...2, values: ["preset","lod","pivot","scale","width-metres","x","y","z"])
    ]

    static func run(_ command: Invocation, project: URL) async throws -> Any {
        let values = command.options
        var options = MeshOptions()
        guard let preset = MeshOptions.Preset(rawValue: values["preset"] ?? "archive"),
              let pivot = MeshOptions.Pivot(rawValue: values["pivot"] ?? "original"),
              values["scale"] == nil || values["width-metres"] == nil else {
            throw CLIError.usage(command.command.usage)
        }
        options.preset = preset
        options.pivot = pivot
        options.lod = try command.integer(values["lod"] ?? "0", in: 0...2, label: "lod")
        for (i, key) in ["x","y","z"].enumerated() {
            options.rotation[i] = Float(try command.number(values[key] ?? "0", in: -360...360, label: key))
        }
        if let width = values["width-metres"] {
            options.widthMetres = Float(try command.number(width, in: 1e-12...1e12, label: "width-metres"))
        }
        options.scale = Float(try command.number(values["scale"] ?? "1", in: 1e-12...1e12, label: "scale"))
        let urls = command.arguments.map { URL(fileURLWithPath: WorkspaceState.path($0)) }
        return try json(MeshStudio.process(urls[0], options: options, to: urls.count == 2 ? urls[1] : nil))
    }
}
