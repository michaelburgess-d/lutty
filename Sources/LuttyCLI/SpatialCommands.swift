import Foundation
import LuttyCore
import LuttyProject

/// Models are immutable. Undo changes which artifact the session points at.
struct SpatialChange: Codable {
    let id: UUID
    let before: SpatialSession?
    let after: SpatialSession?

    var reversed: Self { Self(id: id, before: after, after: before) }

    static func apply(_ changes: [Self], in project: URL) throws {
        var sessions = try SpatialStore.load(in: project)
        // Validate the entire undo range before touching the first session.
        for change in changes {
            guard sessions.first(where: { $0.id == change.id }) == change.before,
                  change.after.map({ $0.id == change.id }) ?? true else {
                throw CLIError.failed("E_HISTORY", "The 3D session changed after this edit.")
            }
            sessions.removeAll { $0.id == change.id }
            if let session = change.after { sessions.append(session) }
        }
        // Coalesce consecutive edits of the same session, including undo back to creation.
        for id in Set(changes.map(\.id)) {
            if let session = sessions.first(where: { $0.id == id }) {
                try SpatialStore.save(session, in: project)
            } else if changes.first(where: { $0.id == id })?.before != nil {
                try SpatialStore.remove(id, in: project)
            }
        }
    }
}

enum SpatialCommands {
    static let help = """
    Use lutty-cli --project PATH.luttyproj spatial … in a Photo & Video project.
    Prepare uses the Media selection when you omit the photos. Processing is local.
    Use session.id from prepare or id from list for SESSION. Inspect shows view IDs,
    inclusion, evidence, warnings and missing originals. Group exposures by view ID.
    Set width in metres if known. Reconstruct writes progress to stderr. Ctrl-C stops
    the job. --resume reuses a finished model or starts again from the saved views.
    Export to a new GLB or website. Room makes a separate experimental sample.
    Recipe saves the choices for replay against unique photo names in one folder.
    Replay analyses those files into a new session. Add --reconstruct to build it.
    Use history undo or history redo for project edits. Exports remain on disk. Nothing is published.
    """

    static let commands: [Command] = [
        .init("spatial prepare [PHOTO|FOLDER...] [--name NAME]", 0...5_000, values: ["name"]),
        .init("spatial list"),
        .init("spatial inspect SESSION", 1...1),
        .init("spatial select SESSION include|exclude VIEW...", 3...5_002),
        .init("spatial group SESSION group|ungroup VIEW...", 3...5_002),
        .init("spatial set SESSION [--name NAME] [--mask on|off] [--width-metres NUMBER|unknown]",
              1...1, values: ["name", "mask", "width-metres"]),
        .init("spatial relink SESSION FOLDER", 2...2),
        .init("spatial reconstruct SESSION [--resume]", 1...1, flags: ["resume"]),
        .init("spatial export SESSION OUTPUT --preset glb|html|website", 2...2, values: ["preset"]),
        .init("spatial recipe SESSION OUTPUT.json", 2...2),
        .init("spatial replay RECIPE.json FOLDER [--name NAME] [--reconstruct]", 2...2, values: ["name"], flags: ["reconstruct"]),
        .init("spatial remove SESSION", 1...1),
        .init("spatial room OUTPUT --preset game|exploration|assets", 1...1, values: ["preset"]),
    ]

    /// No source paths, inferred metadata, model references or executable commands in a recipe.
    private struct Recipe: Codable {
        struct Choice: Codable {
            let file: String
            let included: Bool
            let group: UUID?
        }
        let name: String
        let views: [Choice]
        let mask: Bool
        let widthMetres: Double?
    }

    private static func url(_ path: String) -> URL { URL(fileURLWithPath: WorkspaceState.path(path)) }

    private static func sources(_ files: [String], in folder: URL) throws -> [URL] {
        guard !files.isEmpty, Set(files).count == files.count else {
            throw CLIError.failed("E_MEDIA", "Use unique filenames for relinking and replay.")
        }
        return try files.map { file in
            let source = folder.appendingPathComponent(file)
            guard !file.contains("/"), !file.contains("\0"), MediaFormats.isStill(source),
                  (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw CLIError.failed("E_MEDIA", "Missing or invalid photo “\(file)”.")
            }
            return source
        }
    }

    private static func cancellable<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task {
            let value = try await operation()
            try Task.checkCancellation()
            return value
        }
        let signals = CameraCommands.handleSignals { task.cancel() }
        defer { CameraCommands.stopHandling(signals) }
        do { return try await task.value }
        catch where task.isCancelled || error is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Stopped. The previous session is unchanged.")
        }
    }

    private static func prepare(_ command: Invocation, selection: [String]) async throws -> SpatialSession {
        let recipe: Recipe?
        let urls: [URL]
        if command.command.id == "spatial replay" {
            let input = url(command.arguments[0])
            guard try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CLIError.usage("Choose a local 3D recipe.")
            }
            let handle = try FileHandle(forReadingFrom: input)
            defer { try? handle.close() }
            let limit = 8 * 1024 * 1024
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit, let saved = try? JSONDecoder().decode(Recipe.self, from: data),
                  saved.widthMetres.map({ $0 > 0 && $0.isFinite }) ?? true else {
                throw CLIError.usage("Invalid 3D recipe.")
            }
            recipe = saved
            urls = try sources(saved.views.map(\.file), in: url(command.arguments[1]))
        } else {
            recipe = nil
            let paths = command.arguments.isEmpty ? selection : command.arguments
            urls = try paths.flatMap { path -> [URL] in
                let input = url(path)
                if try input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    return try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles)
                        .filter { MediaFormats.isStill($0) }.sorted { $0.path < $1.path }
                }
                return [input]
            }
        }
        guard !urls.isEmpty, Set(urls).count == urls.count, urls.allSatisfy({ MediaFormats.isStill($0) }) else {
            throw CLIError.failed("E_MEDIA", "Select distinct photos or supply a folder of photos.")
        }
        let name = command["name"] ?? recipe?.name ?? "3D Object"
        var session = try await cancellable { try await SpatialAnalysis.prepare(urls, name: name) }
        if let recipe {
            let choices = Dictionary(uniqueKeysWithValues: recipe.views.map { ($0.file, $0) })
            guard session.views.count == choices.count else { throw CLIError.failed("E_MEDIA", "Incomplete photo set.") }
            for i in session.views.indices {
                guard let choice = choices[session.views[i].url.lastPathComponent] else {
                    throw CLIError.failed("E_MEDIA", "Photo missing from recipe.")
                }
                session.views[i].included = choice.included
                session.views[i].group = choice.group
            }
            session.mask = recipe.mask
            session.widthMetres = recipe.widthMetres
        }
        return session
    }

    static func run(_ command: Invocation, state: WorkspaceState, project: URL) async throws -> (Any, WorkspaceState?) {
        let action = command.command.id
        let args = command.arguments
        let preset = SpatialPreset(rawValue: command["preset"] ?? "")
        if action == "spatial room" {
            guard let preset, [.game, .exploration, .assets].contains(preset) else { throw CLIError.usage(command.command.usage) }
            let output = url(args[0])
            try Render.requireNewFile(output)
            try await SpatialRoom.save(preset: preset, to: output)
            return (try delivery(output, preset), nil)
        }
        var updated = state
        if action == "spatial prepare" || action == "spatial replay" {
            var session = try await prepare(command, selection: state.selected)
            if command["reconstruct"] != nil {
                let model = try await reconstruct(session, in: project)
                session.artifactID = model
            }
            updated.spatialChanges = [.init(id: session.id, before: nil, after: session)]
            return (try report(session, project), updated)
        }
        let sessions = try SpatialStore.load(in: project)
        if action == "spatial list" {
            return (["sessions": sessions.map {
                ["id": $0.id.uuidString, "name": $0.name, "views": $0.views.count, "included": $0.inputs.count] as [String: Any]
            }], nil)
        }
        guard let id = UUID(uuidString: args[0]), let original = sessions.first(where: { $0.id == id }) else {
            throw CLIError.failed("E_NOT_FOUND", "Choose a session ID from spatial list.")
        }
        var session = original
        switch action {
        case "spatial inspect":
            return (try report(session, project), nil)
        case "spatial remove":
            updated.spatialChanges = [.init(id: id, before: original, after: nil)]
            return (["removed": id.uuidString], updated)
        case "spatial select", "spatial group":
            let select = action == "spatial select"
            let modes = select ? ["include", "exclude"] : ["group", "ungroup"]
            guard modes.contains(args[1]) else { throw CLIError.usage(command.command.usage) }
            let views = Set(args.dropFirst(2).compactMap { UUID(uuidString: $0) })
            guard views.count == args.count - 2, views.isSubset(of: Set(session.views.map(\.id))) else {
                throw CLIError.usage("Use distinct view IDs from spatial inspect.")
            }
            let group = UUID()
            for i in session.views.indices where views.contains(session.views[i].id) {
                if select { session.views[i].included = args[1] == "include" }
                else { session.views[i].group = args[1] == "group" ? group : nil }
            }
        case "spatial set":
            guard !command.options.isEmpty else { throw CLIError.usage(command.command.usage) }
            if let name = command["name"] { session.name = name }
            if let mask = command["mask"] {
                guard ["on", "off"].contains(mask) else { throw CLIError.usage(command.command.usage) }
                session.mask = mask == "on"
            }
            if let raw = command["width-metres"] {
                if raw == "unknown" { session.widthMetres = nil }
                else if let width = Double(raw), width.isFinite, width > 0 { session.widthMetres = width }
                else { throw CLIError.usage("Supply a positive width in metres or unknown.") }
            }
        case "spatial relink":
            let paths = try sources(session.views.map { $0.url.lastPathComponent }, in: url(args[1]))
            for i in paths.indices { session.views[i].url = paths[i] }
        case "spatial reconstruct":
            if command["resume"] != nil, let model = try modelURL(session, project) {
                return (try report(session, project).merging(["reused": model.path]) { _, new in new }, nil)
            }
            session.artifactID = try await reconstruct(original, in: project)
        case "spatial recipe":
            let output = url(args[1])
            try Render.requireNewFile(output)
            let views = session.views.map { Recipe.Choice(file: $0.url.lastPathComponent, included: $0.included, group: $0.group) }
            guard Set(views.map(\.file)).count == views.count else { throw CLIError.failed("E_MEDIA", "Use unique filenames.") }
            let recipe = Recipe(name: session.name, views: views, mask: session.mask, widthMetres: session.widthMetres)
            let data = try JSONEncoder().encode(recipe)
            guard data.count <= 8 * 1024 * 1024 else { throw CLIError.failed("E_AUTOMATION", "Recipe exceeds 8 MiB.") }
            try data.write(to: output, options: .withoutOverwriting)
            return (["output": output.path], nil)
        case "spatial export":
            guard let preset, [.glb, .html, .website].contains(preset) else { throw CLIError.usage(command.command.usage) }
            guard let model = try modelURL(session, project) else {
                throw CLIError.failed("E_EXPORT", "Reconstruct this session first.")
            }
            let output = url(args[1])
            try Render.requireNewFile(output)
            try await SpatialExport.save(model: model, widthMetres: session.widthMetres, preset: preset, to: output)
            return (try delivery(output, preset), nil)
        default: throw CLIError.usage(command.command.usage)
        }
        if session.views != original.views || session.mask != original.mask { session.artifactID = nil }
        guard session != original else { return (try report(session, project), nil) }
        updated.spatialChanges = [.init(id: id, before: original, after: session)]
        return (try report(session, project), updated)
    }

    private static func reconstruct(_ session: SpatialSession, in project: URL) async throws -> UUID {
        guard !session.inputs.isEmpty else { throw CLIError.failed("E_MEDIA", "Include photos before reconstruction.") }
        guard session.inputs.allSatisfy({ $0.isFileURL && FileManager.default.isReadableFile(atPath: $0.path) }) else {
            throw CLIError.failed("E_MEDIA", "Relink missing photos or exclude them before reconstruction.")
        }
        let artifact = UUID()
        let output = try SpatialStore.artifact(artifact, in: project)
        try Render.requireNewFile(output)
        try await cancellable {
            try await SpatialReconstruction.build(session, to: output) { fraction, message in
                FileHandle.standardError.write(Data("\(fraction) \(message)\n".utf8))
            }
        }
        return artifact
    }

    private static func modelURL(_ session: SpatialSession, _ project: URL) throws -> URL? {
        guard let id = session.artifactID else { return nil }
        let model = try SpatialStore.artifact(id, in: project)
        return (try? model.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? model : nil
    }

    private static func report(_ session: SpatialSession, _ project: URL) throws -> [String: Any] {
        var result: [String: Any] = [
            "session": try json(session), "included": session.inputs.count,
            "missing": session.views.filter { !FileManager.default.isReadableFile(atPath: $0.url.path) }.map { $0.id.uuidString },
            "scaleKnown": session.widthMetres != nil, "local": true,
        ]
        if let model = try modelURL(session, project) {
            result["model"] = model.path
            result["cameraPoses"] = try json(SpatialCameraPose.read(for: model))
        }
        return result
    }

    private static func delivery(_ output: URL, _ preset: SpatialPreset) throws -> [String: Any] {
        let files = preset == .glb || preset == .html ? [output] : try FileManager.default.subpathsOfDirectory(atPath: output.path)
            .map { output.appendingPathComponent($0) }
        var bytes = 0
        for file in files {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if info.isRegularFile == true { bytes += info.fileSize ?? 0 }
        }
        return ["output": output.path, "preset": preset.rawValue, "bytes": bytes]
    }
}
