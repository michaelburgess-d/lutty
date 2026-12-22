import Foundation
import LuttyCore

extension WorkspaceOperation {
    mutating func changeGrade() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "look import":
            let role = try command.choice(command["role"] ?? "creative", from: ["creative", "input"], label: "role")
            let gamut = try command["gamut"].map {
                try command.choice($0, from: InputProfile.allCases.filter(\.isLog).map(\.cliName), label: "gamut")
            }
            if role == "input", gamut == nil { throw CLIError.usage("Confirm the input gamut with --gamut.") }
            return (try json(state.importLooks(args, role: role, gamut: gamut)), state)
        case "look remove":
            let look = try state.look(args[0])
            state.looks.removeAll { $0.path == look.path }
            for file in state.decisions.keys {
                if state.decisions[file]?.look == look.path { state.decisions[file]?.look = nil }
                if state.decisions[file]?.inputLut == look.path { state.decisions[file]?.inputLut = nil }
                if var layers = state.decisions[file]?.styleLayers {
                    for index in layers.indices where layers[index].styleKey == look.path { layers[index].styleKey = nil }
                    state.decisions[file]?.styleLayers = layers
                }
            }
            return (["removed": look.path], state)
        case "look apply":
            let source = state.decision(try state.item())
            let targets = try state.scope(command["scope"] ?? "current")
            let include = command["include-input"] != nil
            let changes = targets.filter {
                let target = state.decision($0)
                return include && GradeEngine.isVideo(URL(fileURLWithPath: $0)) &&
                    (target.input != source.input || target.inputLut != source.inputLut ||
                        (target.rendering ?? "standard") != (source.rendering ?? "standard"))
            }
            let changedInputs = Set(changes)
            if command["dry-run"] != nil {
                return (["targets": targets, "inputChanges": changes], nil)
            }
            var changed = false
            for file in targets {
                let original = state.decision(file)
                var target = original
                target.look = source.look
                target.strength = source.strength
                if let layers = source.styleLayers {
                    let sanitized = PortableEditRecipe.sanitizedStyleLayers(layers, copyingEdits: true)
                    target.styleLayers = sanitized.isEmpty ? nil : sanitized
                } else {
                    target.styleLayers = nil
                }
                target.auto = source.auto
                target.autoBias = source.autoBias
                if changedInputs.contains(file) {
                    target.input = source.input
                    target.inputLut = source.inputLut
                    target.rendering = source.rendering
                }
                if !WorkspaceHistory.decisionsEqual(original, target) {
                    state.decisions[file] = target
                    changed = true
                }
            }
            return (["targets": targets, "inputChanges": changes], changed ? state : nil)
        default: break
        }
        let file = try state.item(command["file"])
        let original = state.decision(file)
        var grade = original
        switch id {
        case "grade show": return (try json(grade), nil)
        case "look select":
            grade.look = try state.creative(args[0])
            if let strength = command["strength"] { grade.strength = try parseStrength(strength) }
        case "grade input":
            let name = try command.choice(args[0], from: InputProfile.allCases.map(\.cliName), label: "input")
            let profile = InputProfile(cliName: name) ?? .display
            let source = URL(fileURLWithPath: file)
            guard profile.supported(for: source) == profile else {
                switch profile {
                case .cameraRaw: throw CLIError.usage("Camera RAW scene input requires a Sony RAW (.arw) still.")
                case .hlg, .pq: throw CLIError.usage("\(profile.cliName.uppercased()) input requires a video.")
                default: throw CLIError.usage("Log input requires a video.")
                }
            }
            if let lut = command["lut"] {
                if profile.hdrTransferOverride != nil || profile == .cameraRaw {
                    throw CLIError.usage("An input style applies to log input.")
                }
                let selected = try state.look(lut)
                guard selected.status != "unsupported", selected.role == "input", selected.gamut == name else {
                    throw CLIError.failed("E_LOOK", "Import the input style with the matching gamut first.")
                }
                grade.inputLut = selected.path
            } else { grade.inputLut = nil }
            if let rendering = command["rendering"] {
                guard profile.isSceneReferred else {
                    throw CLIError.usage("Rendering applies to log and camera RAW scene input.")
                }
                grade.rendering = try command.choice(rendering, from: LogRendering.allCases.map(\.rawValue), label: "rendering")
            }
            grade.input = profile.rawValue
        case "grade auto":
            let mode = try command.choice(args[0], from: ["off", "default", "auto", "color", "tone"], label: "Auto mode")
            try await AutoBiasCommands.changeModeWithMetadata(mode, file: file, decision: &grade)
        default: break
        }
        guard !WorkspaceHistory.decisionsEqual(original, grade) else {
            return (try json(original), nil)
        }
        state.decisions[file] = grade
        return (try json(grade), state)
    }

    /// Sets Style Controls from each file's own pixels, as the Auto button in Styles does. Controls outside
    /// `--controls`, and controls the method does not estimate, keep their values.
    mutating func autoStyleControls() async throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let method: StyleAutoMethod
        if let name = command["method"] {
            guard let chosen = StyleAutoMethod(rawValue: name) else {
                throw CLIError.usage("Method must be " + StyleAutoMethod.allCases.map(\.rawValue).joined(separator: ", ") + ".")
            }
            method = chosen
        } else {
            method = .standard
        }
        let controls: Set<StyleAutoControl>
        do { controls = try command["controls"].map(StyleAutoControl.parse) ?? StyleAutoControl.all }
        catch { throw CLIError.usage(error.localizedDescription) }
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let files: [String]
        if let file = command["file"] { files = [try state.item(file)] }
        else { files = try state.scope(command["scope"] ?? "current") }
        var results: [[String: Any]] = []
        var changed = false
        for file in files {
            let original = state.decision(file)
            var decision = original
            let grade = try decision.grade(library: state.styleURLs)
            let source = URL(fileURLWithPath: file)
            let editedTime = GradeEngine.isVideo(source) ? (time ?? (file == state.current ? state.transport.time : nil)) : nil
            let estimate = try await GradeEngine(context: SharedCIContexts.working).estimateStyleControls(source: source, grade: grade, method: method,
                                                                         editedTime: editedTime)
            let picture = estimate.applying(to: grade.picture, controls: controls)
            decision.picture = picture == PictureAdjustments() && decision.picture == nil ? nil : picture
            if !WorkspaceHistory.decisionsEqual(original, decision) {
                state.decisions[file] = decision
                changed = true
            }
            results.append(["file": file, "picture": try json(picture), "estimate": try json(estimate),
                            "applied": StyleAutoControl.allCases.filter {
                                controls.contains($0) && estimate.controls.contains($0)
                            }.map(\.rawValue)])
        }
        return (["method": method.rawValue, "files": files, "results": results],
                changed && command["dry-run"] == nil ? state : nil)
    }
}
