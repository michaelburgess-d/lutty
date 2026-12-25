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

    static func changeMode(
        _ mode: String, file: String, decision: inout Decision,
        camera: AutoBiasCameraIdentity? = nil, store: AutoBiasStore = .shared
    ) throws {
        let source = URL(fileURLWithPath: file)
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let before = (AutoMode(rawValue: decision.auto) ?? .folderDefault).resolved(for: source, input: input)
        let after = (AutoMode(rawValue: mode) ?? .folderDefault).resolved(for: source, input: input)
        if after != .off, before == .off || decision.autoBiasBaseline == nil {
            decision.autoBiasBaseline = decision.picture ?? PictureAdjustments()
            if before == .off, decision.autoBias == nil {
                let entries = try store.entries()
                let entry = AutoBiasStore.resolve(entries, camera: camera, profile: input, kind: .init(source: source))
                decision.autoBias = try entry?.resolvedOffset()
            }
        }
        decision.auto = mode
    }

    static func changeModeWithMetadata(
        _ mode: String, file: String, decision: inout Decision,
        store: AutoBiasStore = .shared
    ) async throws {
        let source = URL(fileURLWithPath: file)
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let before = (AutoMode(rawValue: decision.auto) ?? .folderDefault).resolved(for: source, input: input)
        let after = (AutoMode(rawValue: mode) ?? .folderDefault).resolved(for: source, input: input)
        let camera: AutoBiasCameraIdentity?
        if before == .off, after != .off, decision.autoBias == nil {
            camera = await readCameraIdentity(for: source)
        } else {
            camera = nil
        }
        try changeMode(mode, file: file, decision: &decision, camera: camera, store: store)
    }

    static func saveFrom(
        _ command: Invocation, state: WorkspaceState,
        camera: AutoBiasCameraIdentity? = nil, store: AutoBiasStore = .shared
    ) throws -> Any {
        let (output, _) = try saveFromApplying(
            command, state: state, camera: camera, applyHere: false, store: store
        )
        return output
    }

    static func saveFromWithMetadata(
        _ command: Invocation, state: WorkspaceState,
        store: AutoBiasStore = .shared
    ) async throws -> Any {
        let (output, _) = try await saveFromApplyingWithMetadata(
            command, state: state, applyHere: false, store: store
        )
        return output
    }

    static func saveFromApplyingWithMetadata(
        _ command: Invocation, state: WorkspaceState,
        applyHere: Bool = true,
        store: AutoBiasStore = .shared
    ) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command.arguments.first)
        let decision = state.decision(file)
        let source = URL(fileURLWithPath: file)
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let mode = (AutoMode(rawValue: decision.auto) ?? .folderDefault).resolved(for: source, input: input)
        if applyHere, mode == .off {
            throw CLIError.usage("Enable Auto before using --apply-here.")
        }
        guard decision.autoBiasBaseline != nil else {
            throw CLIError.usage("Enable Auto or run Auto Adjust before adjusting Picture controls to save a Personal Auto offset.")
        }
        let camera = await readCameraIdentity(for: source)
        return try saveFromApplying(command, state: state, camera: camera, applyHere: applyHere, store: store)
    }

    private static func saveFromApplying(
        _ command: Invocation, state: WorkspaceState,
        camera: AutoBiasCameraIdentity?,
        applyHere: Bool,
        store: AutoBiasStore
    ) throws -> (Any, WorkspaceState?) {
        let file = try state.item(command.arguments.first)
        var decision = state.decision(file)
        let source = URL(fileURLWithPath: file)
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let mode = (AutoMode(rawValue: decision.auto) ?? .folderDefault).resolved(for: source, input: input)
        if applyHere, mode == .off {
            throw CLIError.usage("Enable Auto before using --apply-here.")
        }
        guard let baseline = decision.autoBiasBaseline else {
            throw CLIError.usage("Enable Auto or run Auto Adjust before adjusting Picture controls to save a Personal Auto offset.")
        }
        let picture = decision.picture ?? PictureAdjustments()
        let adjusted = mode != .off
            ? (decision.autoBias?.applying(to: picture) ?? picture)
            : picture
        let bias = try AutoBias.difference(from: baseline, to: adjusted)
        guard !bias.isEmpty else { throw CLIError.usage("Adjust a Picture control after enabling Auto.") }
        let kind = AutoBiasKey.Kind(source: source)
        let key = AutoBiasKey.preferred(camera: camera, profile: input, kind: kind)
        let primary = AutoBiasStore.Entry(key: key, offset: bias)
        var entries = [primary]
        if command["include-fallback"] != nil {
            let fallbackKey = AutoBiasKey(kind: kind)
            if fallbackKey != key {
                entries.append(AutoBiasStore.Entry(key: fallbackKey, offset: bias))
            }
        }
        try store.set(entries)
        guard applyHere else {
            return (try json(primary), nil)
        }
        let carriedPicture = AutoBias.resetControls(in: picture, to: baseline)
        decision.picture = carriedPicture.isIdentity ? nil : carriedPicture
        decision.autoBias = bias
        var next = state
        next.decisions[file] = decision
        return (try json(primary), next)
    }

    static func update(
        _ command: Invocation, state: WorkspaceState,
        cameras: [URL: AutoBiasCameraIdentity] = [:], store: AutoBiasStore = .shared
    ) throws -> (Any, WorkspaceState?) {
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
            let entry = AutoBiasStore.resolve(
                entries, camera: cameras[source], profile: input, kind: .init(source: source)
            )
            let bias = try entry?.resolvedOffset()
            guard decision.autoBias != bias else { continue }
            decision.autoBias = bias
            next.decisions[file] = decision
            updated.append(file)
        }
        return (["files": files, "updated": updated], updated.isEmpty ? nil : next)
    }

    /// Takes the remembered tweaks off one file, as Turn Off Remembered Tweaks for This File does. They stay remembered
    /// for other files.
    static func clear(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        let file = try state.item(command.arguments.first)
        var decision = state.decision(file)
        guard decision.autoBias != nil else { return (["file": file, "cleared": false], nil) }
        decision.autoBias = nil
        var next = state
        next.decisions[file] = decision
        return (["file": file, "cleared": true], next)
    }

    static func updateWithMetadata(
        _ command: Invocation, state: WorkspaceState,
        store: AutoBiasStore = .shared
    ) async throws -> (Any, WorkspaceState?) {
        let files = try state.scope(command["scope"] ?? "current")
        let activeSources: [URL] = files.compactMap { file in
            let source = URL(fileURLWithPath: file)
            let decision = state.decision(file)
            let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
            let mode = AutoMode(rawValue: decision.auto) ?? .folderDefault
            return mode.resolved(for: source, input: input) != .off ? source : nil
        }
        let cameras = await readCameraIdentities(for: activeSources)
        return try update(command, state: state, cameras: cameras, store: store)
    }

    private static func key(_ command: Invocation) throws -> AutoBiasKey {
        let camera = try Self.camera(command)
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
        return AutoBiasKey(camera: camera, profile: profile, kind: kind)
    }

    private static func camera(_ command: Invocation) throws -> AutoBiasCameraIdentity? {
        let rawMake = command["camera-make"]
        let rawModel = command["camera-model"]
        guard rawMake != nil || rawModel != nil else { return nil }
        if let rawMake, AutoBiasCameraIdentity(make: rawMake, model: nil) == nil {
            throw CLIError.usage("Enter a valid camera make.")
        }
        if let rawModel, AutoBiasCameraIdentity(make: nil, model: rawModel) == nil {
            throw CLIError.usage("Enter a valid camera model.")
        }
        guard let identity = AutoBiasCameraIdentity(make: rawMake, model: rawModel) else {
            throw CLIError.usage("Enter a valid camera make or model.")
        }
        return identity
    }

    static func resolveBias(
        for source: URL,
        input: InputProfile,
        entries: [AutoBiasStore.Entry],
        cameras: [URL: AutoBiasCameraIdentity]
    ) throws -> AutoBias? {
        guard !entries.isEmpty else { return nil }
        let entry = AutoBiasStore.resolve(
            entries, camera: cameras[source], profile: input, kind: .init(source: source)
        )
        return try entry?.resolvedOffset()
    }

    private static func readCameraIdentity(for source: URL) async -> AutoBiasCameraIdentity? {
        await readCameraIdentities(for: [source])[source]
    }

    static func readCameraIdentities(for sources: [URL]) async -> [URL: AutoBiasCameraIdentity] {
        guard !sources.isEmpty else { return [:] }
        var startRevisions: [URL: UnifyFileFingerprint] = [:]
        var present: [URL] = []
        for source in sources where startRevisions[source] == nil {
            if let revision = UnifyFileFingerprint.resolved(source) {
                startRevisions[source] = revision
                present.append(source)
            }
        }
        guard !present.isEmpty else { return [:] }
        let catalog: [URL: MediaMetadata]
        do {
            catalog = try await MediaMetadataReader.readCatalog(present)
        } catch {
            // Fall back per file so one unreadable or timed-out file does not drop camera identity for others.
            var fallback: [URL: MediaMetadata] = [:]
            for source in present {
                guard !Task.isCancelled else { return [:] }
                if let metadata = try? await MediaMetadataReader.read(source) {
                    fallback[source] = metadata
                }
            }
            catalog = fallback
        }
        guard !Task.isCancelled else { return [:] }
        var cameras: [URL: AutoBiasCameraIdentity] = [:]
        for (source, metadata) in catalog {
            guard UnifyFileFingerprint.resolved(source) == startRevisions[source],
                  let identity = AutoBiasCameraIdentity(metadata: metadata) else { continue }
            cameras[source] = identity
        }
        return cameras
    }
}
