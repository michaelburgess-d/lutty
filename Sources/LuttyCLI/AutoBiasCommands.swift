import Foundation
import LuttyCore

enum AutoBiasCommands {
    static func preferences(_ command: Invocation, store: AutoBiasStore = .shared) throws -> Any {
        switch command.command.id {
        case "auto bias list":
            return ["entries": try json(store.entries())]
        case "auto bias set":
            let key = try key(command)
            let strength = try command.number(command["strength"] ?? "1", in: 0...1, label: "strength")
            let offset: AutoBias
            do { offset = try JSONDecoder().decode(AutoBias.self, from: Data(command.arguments[0].utf8)) }
            catch { throw CLIError.usage("Enter an object of numeric Picture offsets, such as {\"warmth\":0.12}.") }
            let entry = AutoBiasStore.Entry(key: key, offset: offset, strength: strength)
            try store.set(entry)
            return try json(entry)
        case "auto bias remove":
            let key = try key(command)
            try store.remove(key)
            return ["removed": try json(key)]
        default:
            throw CLIError.usage("Choose auto bias list, set, or remove.")
        }
    }

    static func changeMode(_ mode: String, file: String, decision: inout Decision, store: AutoBiasStore = .shared) throws {
        let source = URL(fileURLWithPath: file)
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let before = (AutoMode(rawValue: decision.auto) ?? .folderDefault).resolved(for: source, input: input)
        let after = (AutoMode(rawValue: mode) ?? .folderDefault).resolved(for: source, input: input)
        if after != .off, before == .off || decision.autoBiasBaseline == nil {
            decision.autoBiasBaseline = decision.picture ?? PictureAdjustments()
            if before == .off, decision.autoBias == nil {
                let entries = try store.entries()
                let entry = AutoBiasStore.resolve(entries, profile: input, kind: .init(source: source))
                decision.autoBias = try entry?.resolvedOffset()
            }
        }
        decision.auto = mode
    }

    static func saveFrom(_ command: Invocation, state: WorkspaceState, store: AutoBiasStore = .shared) throws -> Any {
        let file = try state.item(command.arguments.first)
        let decision = state.decision(file)
        let source = URL(fileURLWithPath: file)
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let mode = (AutoMode(rawValue: decision.auto) ?? .folderDefault).resolved(for: source, input: input)
        guard mode != .off, let baseline = decision.autoBiasBaseline else {
            throw CLIError.usage("Enable Auto before adjusting Picture controls to save a Personal Auto offset.")
        }
        let picture = decision.picture ?? PictureAdjustments()
        let adjusted = decision.autoBias?.applying(to: picture) ?? picture
        let bias = try AutoBias.difference(from: baseline, to: adjusted)
        guard !bias.isEmpty else { throw CLIError.usage("Adjust a Picture control after enabling Auto.") }
        let key = AutoBiasKey(profile: input, kind: .init(source: source))
        let entry = AutoBiasStore.Entry(key: key, offset: bias)
        try store.set(entry)
        return try json(entry)
    }

    static func update(_ command: Invocation, state: WorkspaceState, store: AutoBiasStore = .shared)
        throws -> (Any, WorkspaceState?) {
        let files = try state.scope(command["scope"] ?? "current")
        let entries = try store.entries()
        var updated: [String] = []
        var next = state
        for file in files {
            let source = URL(fileURLWithPath: file)
            var decision = state.decision(file)
            let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
            let mode = AutoMode(rawValue: decision.auto) ?? .folderDefault
            guard mode.resolved(for: source, input: input) != .off else { continue }
            let entry = AutoBiasStore.resolve(entries, profile: input, kind: .init(source: source))
            let bias = try entry?.resolvedOffset()
            guard decision.autoBias != bias else { continue }
            decision.autoBias = bias
            next.decisions[file] = decision
            updated.append(file)
        }
        return (["files": files, "updated": updated], updated.isEmpty ? nil : next)
    }

    private static func key(_ command: Invocation) throws -> AutoBiasKey {
        let profile = try command["profile"].map { value in
            guard let profile = InputProfile(cliName: value) else { throw CLIError.usage("Choose a valid input profile.") }
            return profile
        }
        let kind = try command["kind"].map { value in
            guard let kind = AutoBiasKey.Kind(rawValue: value) else { throw CLIError.usage("Choose still or video.") }
            return kind
        }
        if let profile, (profile.requiresVideo && kind == .still) || (profile == .cameraRaw && kind == .video) {
            throw CLIError.usage("Choose a kind that supports the input profile.")
        }
        return AutoBiasKey(profile: profile, kind: kind)
    }
}
