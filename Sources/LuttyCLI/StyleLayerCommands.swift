import Foundation
import LuttyCore

enum StyleLayerCommands {
    static func run(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        switch command.command.id {
        case "style custom list":
            let styles = try loadedCustomStyles(state: state)
            return (["styles": try json(styles)], nil)
        case "style custom save":
            return try saveCustomStyle(command, state: state)
        case "style custom apply":
            return try applyCustomStyle(command, state: state)
        case "style custom rename":
            return try renameCustomStyle(command, state: state)
        case "style custom delete":
            return try deleteCustomStyle(command, state: state)
        case "style layers move-adjustments":
            return try moveAdjustments(command, state: state)
        default:
            break
        }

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
        case "style layers add-adjustment":
            let preset: LocalMaskBrushPreset?
            if let rawPreset = command["preset"] {
                guard let parsed = LocalMaskBrushPreset(rawValue: rawPreset) else {
                    let allowed = LocalMaskBrushPreset.allCases.map(\.rawValue).joined(separator: ", ")
                    throw CLIError.usage("Unknown brush preset '\(rawPreset)'. Choose from \(allowed).")
                }
                preset = parsed
            } else {
                preset = nil
            }
            let rawName = command["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name: String
            if !rawName.isEmpty {
                name = rawName
            } else if let preset {
                name = StyleStackEditing.uniqueLayerName(base: "\(preset.title) Mask", in: layers)
            } else {
                name = "Adjustment Brush"
            }
            let rawMask = command["mask"] ?? StyleMaskMode.brush.rawValue
            var smartConfig: SmartMaskConfig?
            let mask: StyleMaskMode
            if rawMask.hasPrefix("smart:") {
                // `smart:object` needs a tracked seed keyframe; create it with `mask set --kind object`.
                let kindName = try command.choice(
                    String(rawMask.dropFirst("smart:".count)),
                    from: ["subject", "person", "click", "depth",
                           SmartMaskKind.cameraHair.rawValue,
                           SmartMaskKind.cameraSkin.rawValue,
                           SmartMaskKind.cameraSky.rawValue],
                    label: "mask"
                )
                smartConfig = SmartMaskConfig(kind: SmartMaskKind(rawValue: kindName))
                mask = .smart
            } else {
                let maskRaw = try command.choice(rawMask,
                                                 from: ["whole", "brush", "inverseBrush"], label: "mask")
                mask = StyleMaskMode(rawValue: maskRaw) ?? .brush
            }
            let strength = try command.number(command["strength"] ?? "1", in: 0...1, label: "strength")
            let index = try command.integer(command["at"] ?? String(layers.count), in: 0...layers.count, label: "at")
            var adjustments = preset?.adjustments ?? PictureAdjustments()
            if let rawAdjustments = command["adjustments"] {
                let data = Data(rawAdjustments.utf8)
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CLIError.usage("Adjustments must be a JSON object.")
                }
                adjustments = try EditRecipe.updatingPicture(adjustments, with: object)
                guard adjustments.vignette == 0 else {
                    throw CLIError.usage("Vignette applies to the whole cropped frame and cannot be set on an adjustment layer.")
                }
                guard !adjustments.hasDepthEffects else {
                    throw CLIError.usage("Depth effects apply to the whole frame and cannot be set on an adjustment layer.")
                }
            }
            var layer = StyleLayerDecision.adjustmentBrush(
                name: name,
                adjustments: adjustments,
                mask: mask,
                strength: strength
            )
            if let smartConfig {
                SmartMaskEditing.apply(smartConfig, to: &layer)
            }
            do { try layer.validateAdjustmentLayer() }
            catch { throw CLIError.usage(error.localizedDescription) }
            do { try SmartMaskEditing.validate(layer) }
            catch { throw CLIError.usage(error.localizedDescription) }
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

    private static func moveAdjustments(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        var decision = state.decision(file)
        let grade = try decision.grade(library: state.styleURLs)
        let plan = AdjustmentBrushTransfer.plan(for: grade)
        let selected: Set<AdjustmentBrushTransfer.Control>
        if let rawControls = command["controls"] {
            let tokens = rawControls.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard !tokens.isEmpty, tokens.allSatisfy({ !$0.isEmpty }) else {
                throw CLIError.usage("Specify a comma-separated list of picture controls for --controls.")
            }
            var parsed: Set<AdjustmentBrushTransfer.Control> = []
            for token in tokens {
                guard let control = AdjustmentBrushTransfer.Control(rawValue: token) else {
                    let allowed = AdjustmentBrushTransfer.Control.allCases.map(\.rawValue).joined(separator: ", ")
                    throw CLIError.usage("Unknown control \(token). Choose from \(allowed).")
                }
                parsed.insert(control)
            }
            selected = parsed
        } else {
            selected = Set(plan.eligibleControls)
            guard !selected.isEmpty else {
                let reason = plan.globalOnlyControls.first?.reason
                    ?? "There are no active eligible picture adjustments to move."
                throw CLIError.failed("E_OPERATION", reason)
            }
        }

        let fill = command["fill"] != nil
        let name = command["name"] ?? "Adjustment Brush"
        let movedGrade: Grade
        let layerID: UUID
        do {
            (movedGrade, layerID) = try AdjustmentBrushTransfer.move(
                selected,
                in: grade,
                fillMask: fill,
                layerName: name,
                lookStyleKey: decision.look
            )
        } catch {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }

        decision.picture = movedGrade.picture == PictureAdjustments() ? nil : movedGrade.picture
        decision.styleLayers = movedGrade.styleLayers.isEmpty ? nil : movedGrade.styleLayers
        if movedGrade.look == nil && decision.look != nil {
            decision.look = nil
            decision.strength = 1
        }

        var next = state
        next.decisions[file] = decision

        let moved = AdjustmentBrushTransfer.Control.allCases
            .filter(selected.contains)
            .map(\.rawValue)
        let keptGlobal = AdjustmentBrushTransfer.Control.allCases
            .filter { $0.isActive(in: movedGrade.picture) }
            .map(\.rawValue)
        let layer = movedGrade.styleLayers.first(where: { $0.id == layerID })
        var result: [String: Any] = [
            "file": file,
            "moved": moved,
            "keptGlobal": keptGlobal,
            "layers": try json(movedGrade.styleLayers),
            "picture": try json(movedGrade.picture),
        ]
        if let layer { result["layer"] = try json(layer) }
        return (result, next)
    }

    private static func loadedCustomStyles(state: WorkspaceState, store: CustomStyleStore = .shared) throws -> [CustomAdjustmentStyle] {
        if let legacy = state.customStyles, !legacy.isEmpty {
            do {
                return try store.mergeLegacyStyles(legacy)
            } catch let error as LuttyError {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
        }
        return store.load()
    }

    private static func saveCustomStyle(_ command: Invocation, state: WorkspaceState, store: CustomStyleStore = .shared) throws -> (Any, WorkspaceState?) {
        let name: String
        do { name = try CustomAdjustmentStyle.validatedName(command.arguments[0]) }
        catch { throw CLIError.usage(error.localizedDescription) }

        let file = try state.item(command["file"])
        let decision = state.decision(file)
        let adjustments: PictureAdjustments
        var styleKey: String? = nil
        var texture: StyleTexture? = nil
        if let rawLayer = command["layer"] {
            let layers = decision.styleLayers ?? []
            let idx = try Self.index(of: rawLayer, in: layers)
            let layer = layers[idx]
            let layerAdjustments = (layer.adjustments ?? PictureAdjustments()).withoutVignette
            let layerTexture = layer.texture?.isActive == true ? layer.texture : nil
            let layerKey = layer.styleKey?.isEmpty == true ? nil : layer.styleKey
            guard layer.adjustments != nil || layerKey != nil || layerTexture != nil else {
                throw CLIError.usage("The selected layer has no style, texture, or adjustments to save.")
            }
            adjustments = layerAdjustments
            styleKey = layerKey
            texture = layerTexture
        } else {
            adjustments = (decision.picture ?? PictureAdjustments()).withoutVignette
        }

        guard adjustments != PictureAdjustments() || styleKey != nil || texture?.isActive == true else {
            throw CLIError.usage("Adjust at least one control before saving a custom style.")
        }

        let existing = try loadedCustomStyles(state: state, store: store)
        let now = Date()
        let style: CustomAdjustmentStyle
        if let match = existing.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            style = CustomAdjustmentStyle(
                id: match.id,
                name: name,
                adjustments: adjustments,
                createdAt: match.createdAt,
                updatedAt: now,
                styleKey: styleKey,
                texture: texture
            )
        } else {
            style = CustomAdjustmentStyle(
                name: name,
                adjustments: adjustments,
                createdAt: now,
                updatedAt: now,
                styleKey: styleKey,
                texture: texture
            )
        }
        let styles: [CustomAdjustmentStyle]
        do {
            styles = try store.upsert(style)
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }
        return (["style": try json(style), "styles": try json(styles)], nil)
    }

    private static func applyCustomStyle(_ command: Invocation, state: WorkspaceState, store: CustomStyleStore = .shared) throws -> (Any, WorkspaceState?) {
        let available = try loadedCustomStyles(state: state, store: store)
        let style = try resolveCustomStyle(command.arguments[0], in: available)
        let mode = try command.choice(command["mode"] ?? "stack",
                                      from: ["only", "stack", "brush", "brush-out"], label: "mode")
        let file = try state.item(command["file"])
        var decision = state.decision(file)
        var layers = decision.styleLayers ?? []
        let layer: StyleLayerDecision
        switch mode {
        case "only":
            let localMasks = layers.filter { $0.mask != .whole }
            let added = style.makeBaseLayers()
            layer = added[0]
            layers = added + localMasks
            decision.look = nil
            decision.strength = 1
        case "stack":
            let added = style.makeBaseLayers()
            layer = added[0]
            if let firstLocalMask = layers.firstIndex(where: { $0.mask != .whole }) {
                layers.insert(contentsOf: added, at: firstLocalMask)
            } else {
                layers.append(contentsOf: added)
            }
        case "brush":
            layer = style.makeLayer(mask: .brush)
            layers.append(layer)
        case "brush-out":
            layer = style.makeLayer(mask: .inverseBrush)
            layers.append(layer)
        default:
            throw CLIError.usage("Choose only, stack, brush, or brush-out for --mode.")
        }
        decision.styleLayers = layers
        var next = state
        next.decisions[file] = decision
        return ([
            "file": file,
            "style": try json(style),
            "layer": try json(layer),
            "layers": try json(layers),
        ], next)
    }

    private static func renameCustomStyle(_ command: Invocation, state: WorkspaceState, store: CustomStyleStore = .shared) throws -> (Any, WorkspaceState?) {
        let newName: String
        do { newName = try CustomAdjustmentStyle.validatedName(command.arguments[1]) }
        catch { throw CLIError.usage(error.localizedDescription) }

        let styles = try loadedCustomStyles(state: state, store: store)
        let target = try resolveCustomStyle(command.arguments[0], in: styles)
        let updatedStyles: [CustomAdjustmentStyle]
        do {
            updatedStyles = try store.rename(id: target.id, to: newName)
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }
        let updated = updatedStyles.first(where: { $0.id == target.id }) ?? target
        return (["style": try json(updated), "styles": try json(updatedStyles)], nil)
    }

    private static func deleteCustomStyle(_ command: Invocation, state: WorkspaceState, store: CustomStyleStore = .shared) throws -> (Any, WorkspaceState?) {
        let styles = try loadedCustomStyles(state: state, store: store)
        let target = try resolveCustomStyle(command.arguments[0], in: styles)
        let remaining: [CustomAdjustmentStyle]
        do {
            remaining = try store.remove(id: target.id)
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }
        return (["deleted": try json(target), "styles": try json(remaining)], nil)
    }

    private static func resolveCustomStyle(_ raw: String, in styles: [CustomAdjustmentStyle]) throws -> CustomAdjustmentStyle {
        if let id = UUID(uuidString: raw), let match = styles.first(where: { $0.id == id }) {
            return match
        }
        let exact = styles.filter { $0.name == raw }
        if exact.count == 1, let match = exact.first {
            return match
        }
        if exact.count > 1 {
            throw CLIError.failed("E_LOOK", "Multiple custom styles are named \(raw). Specify the style UUID instead.")
        }
        let insensitive = styles.filter { $0.name.caseInsensitiveCompare(raw) == .orderedSame }
        if insensitive.count == 1, let match = insensitive.first {
            return match
        }
        if insensitive.count > 1 {
            throw CLIError.failed("E_LOOK", "Multiple custom styles match \(raw). Specify the style UUID instead.")
        }
        throw CLIError.failed("E_LOOK", "Custom style \(raw) was not found.")
    }

    private static func index(of raw: String, in layers: [StyleLayerDecision]) throws -> Int {
        guard let id = UUID(uuidString: raw), let index = layers.firstIndex(where: { $0.id == id }) else {
            throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
        }
        return index
    }
}
