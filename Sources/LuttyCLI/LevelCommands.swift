import Foundation
import LuttyProject

enum LevelCommands {
    static let commands: [Command] = [
        .init("spatial level-show"),
        .init("spatial level-add KIND ID", 2...2),
        .init("spatial level-remove ID", 1...1),
        .init("spatial level-set ID [--name NAME] [--x M] [--y M] [--z M] [--yaw DEG] [--scale N] [--finish original|oak|sage|ink|plaster] [--hotspot TEXT] [--movable on|off] [--walkable on|off] [--collider on|off] [--hinge left|right]",
              1...1, values: ["name","x","y","z","yaw","scale","finish","hotspot","movable","walkable","collider","hinge"]),
        .init("spatial level-world [--spawn-x M] [--spawn-z M] [--lamp-x M] [--lamp-y M] [--lamp-z M] [--power N] [--entry-power N]",
              values: ["spawn-x","spawn-z","lamp-x","lamp-y","lamp-z","power","entry-power"]),
        .init("spatial level-undo"),
        .init("spatial level-redo"),
        .init("spatial level-recipe OUTPUT.json", 1...1),
        .init("spatial level-replay RECIPE.json", 1...1),
        .init("spatial level-export OUTPUT --preset game|exploration|assets", 1...1, values: ["preset"])
    ]

    static func run(_ command: Invocation, project: URL) async throws -> Any {
        let file = project.appendingPathComponent("LevelHistory.json")
        var history = LevelHistory()
        if FileManager.default.fileExists(atPath: file.path) {
            history = try JSONDecoder().decode(LevelHistory.self, from: Data(contentsOf: file))
        }
        var scene = history.scene
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let args = command.arguments
        let usage = CLIError.usage(command.command.usage)
        func path() -> URL { URL(fileURLWithPath: WorkspaceState.path(args[0])) }
        func number(_ key: String, _ current: Double) throws -> Double {
            guard let text = command[key] else { return current }
            guard let value = Double(text), value.isFinite else { throw usage }
            return value
        }
        func flag(_ key: String, _ current: Bool) throws -> Bool {
            guard let text = command[key] else { return current }
            guard ["on","off"].contains(text) else { throw usage }
            return text == "on"
        }
        switch command.command.id {
        case "spatial level-show": break
        case "spatial level-recipe":
            try scene.validate()
            try encoder.encode(scene).write(to: path(), options: .withoutOverwriting)
            return ["output": path().path]
        case "spatial level-export":
            guard let preset = SpatialPreset(rawValue: command["preset"] ?? ""),
                  [.game,.exploration,.assets].contains(preset) else { throw usage }
            try await scene.export(preset, to: path())
            return ["output": path().path]
        case "spatial level-replay":
            scene = try JSONDecoder().decode(LevelRecipe.self, from: Data(contentsOf: path()))
        case "spatial level-undo":
            guard history.canUndo else { throw CLIError.failed("E_HISTORY", "Nothing to undo.") }
            history.undo()
            scene = history.scene
        case "spatial level-redo":
            guard history.canRedo else { throw CLIError.failed("E_HISTORY", "Nothing to redo.") }
            history.redo()
            scene = history.scene
        case "spatial level-add":
            guard let kind = LevelRecipe.Kind(rawValue: args[0]) else { throw usage }
            scene.nodes.append(.init(kind, id: args[1]))
        case "spatial level-world":
            guard !command.options.isEmpty else { throw usage }
            scene.spawnX = try number("spawn-x", scene.spawnX)
            scene.spawnZ = try number("spawn-z", scene.spawnZ)
            scene.lampX = try number("lamp-x", scene.lampX)
            scene.lampY = try number("lamp-y", scene.lampY)
            scene.lampZ = try number("lamp-z", scene.lampZ)
            scene.power = try number("power", scene.power)
            scene.entryPower = try number("entry-power", scene.entryPower)
        case "spatial level-set", "spatial level-remove":
            guard let i = scene.nodes.firstIndex(where: { $0.id == args[0] }) else { throw usage }
            if command.command.id == "spatial level-remove" { scene.nodes.remove(at: i); break }
            guard !command.options.isEmpty else { throw usage }
            var node = scene.nodes[i]
            node.name = command["name"] ?? node.name
            node.hotspot = command["hotspot"] ?? node.hotspot
            if let hinge = command["hinge"] {
                guard node.kind == .door, ["left","right"].contains(hinge) else { throw usage }
                node.rightHinge = hinge == "right"
            }
            node.x = try number("x", node.x)
            node.y = try number("y", node.y)
            node.z = try number("z", node.z)
            node.yaw = try number("yaw", node.yaw)
            node.scale = try number("scale", node.scale)
            node.movable = try flag("movable", node.movable)
            node.collider = try flag("collider", node.collider)
            node.walkable = try flag("walkable", node.walkable)
            if let finish = command["finish"] {
                guard let value = LevelRecipe.Finish(rawValue: finish) else { throw usage }
                node.finish = value
            }
            scene.nodes[i] = node
        default: throw usage
        }
        try scene.validate()
        if command.command.id != "spatial level-show" {
            history.apply(scene)
            try encoder.encode(history).write(to: file, options: .atomic)
        }
        return try JSONSerialization.jsonObject(with: encoder.encode(scene))
    }
}
