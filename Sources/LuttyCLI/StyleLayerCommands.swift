import Foundation
import LuttyCore

enum StyleLayerCommands {
    static func run(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        var decision = state.decision(file)
        let original = decision.styleLayers ?? []
        var layers = original
        var changedLayer: StyleLayerDecision?

        switch command.command.id {
        case "style layers list":
            break
        case "style layers add":
            let key = try state.creative(command.arguments[0])
            let name: String
            if let key {
                name = try StockLook(rawValue: key)?.title ?? state.look(key).title
            } else {
                name = "Style layer"
            }
            let strength = try command.number(command["strength"] ?? "1", in: 0...1, label: "strength")
            let index = try command.integer(command["at"] ?? String(layers.count), in: 0...layers.count, label: "at")
            let layer = StyleLayerDecision(name: name, styleKey: key, strength: strength)
            layers.insert(layer, at: index)
            changedLayer = layer
        case "style layers set":
            let index = try Self.index(of: command.arguments[0], in: layers)
            let data = Data(command.arguments[1].utf8)
            guard let changes = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  changes["id"] == nil else {
                throw CLIError.usage("Provide a JSON object of layer settings without an id.")
            }
            let layer = try EditRecipe.updatingStyleLayer(layers[index], with: changes, state: state)
            if changes["strength"] != nil, !(0...1).contains(layer.strength) {
                throw CLIError.usage("Layer strength must be between 0 and 1.")
            }
            layers[index] = layer
            changedLayer = layer
        case "style layers move":
            let oldIndex = try Self.index(of: command.arguments[0], in: layers)
            let newIndex = try command.integer(command.arguments[1], in: 0...(layers.count - 1), label: "index")
            let layer = layers.remove(at: oldIndex)
            layers.insert(layer, at: newIndex)
            changedLayer = layer
        case "style layers remove":
            layers.remove(at: try Self.index(of: command.arguments[0], in: layers))
        default:
            throw CLIError.usage("Choose a style layer command.")
        }

        var result: [String: Any] = ["file": file, "layers": try json(layers)]
        if let key = decision.look { result["baseLook"] = ["styleKey": key, "strength": decision.strength] }
        if let changedLayer { result["layer"] = try json(changedLayer) }
        guard original != layers else { return (result, nil) }
        decision.styleLayers = layers.isEmpty ? nil : layers
        var next = state
        next.decisions[file] = decision
        return (result, next)
    }

    private static func index(of raw: String, in layers: [StyleLayerDecision]) throws -> Int {
        guard let id = UUID(uuidString: raw), let index = layers.firstIndex(where: { $0.id == id }) else {
            throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
        }
        return index
    }
}
