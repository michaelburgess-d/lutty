import LuttyProject
import AppKit
import CoreImage
import Foundation
import LuttyCamera
import LuttyCore
import LuttyUnify

@main
struct LuttyCLI {
    static let legacy = [
        Command("frame SOURCE OUTPUT [--lut FILE] [--slog3] [--input PROFILE] [--time SECONDS]", 2...2,
                values: ["lut", "time", "input"], flags: ["slog3"]),
        Command("export SOURCE OUTPUT [--lut FILE] [--slog3] [--input PROFILE]", 2...2,
                values: ["lut", "input"], flags: ["slog3"]),
    ]

    static func main() async {
        let initialArgs = CommandLine.arguments.dropFirst()
        if initialArgs.count == 1, initialArgs.first == SharedCommands.copyWorkerFlag {
            await SharedCommands.runCopyWorker()
            return
        }
        LuttyBuiltInPlugins.registerAll()
        var args = initialArgs
        var forceJSON = false
        var workspace: String?
        var project: String?
        var human = false
        do {
            if args.count == 2, args.first == "--export-worker", let workspace = args.last {
                try await ExportQueue.run(workspace)
                return
            }
            if args.count == 1, args.first == PhotosPermission.option {
                await PhotosPermission.answer()
                return
            }
            while let argument = args.first {
                if argument == "--json" {
                    forceJSON = true
                    args.removeFirst()
                } else if argument == "--workspace" {
                    args.removeFirst()
                    guard let path = args.popFirst(), workspace == nil, !path.hasPrefix("--") else {
                        throw CLIError.usage("--workspace takes one file path.")
                    }
                    workspace = path
                } else if argument == "--project" {
                    args.removeFirst()
                    guard let path = args.popFirst(), project == nil, !path.hasPrefix("--") else {
                        throw CLIError.usage("--project takes one package path.")
                    }
                    project = path
                } else { break }
            }
            if workspace != nil && project != nil {
                throw CLIError.usage("Use either --project or --workspace, not both.")
            }
            if args.isEmpty || args == ["--help"] || args == ["help"] {
                print(help())
                return
            }
            if args == ["help", "spatial"] || args == ["spatial", "--help"] {
                let usage = SpatialCommands.commands.map(\.usage)
                if forceJSON { try emit(["ok": true, "result": ["guide": SpatialCommands.help, "commands": usage]]) }
                else { print(SpatialCommands.help + "\n\n" + usage.joined(separator: "\n")) }
                return
            }
            if args == ["help", "frames"] || args == ["frames"] ||
                args == ["frames", "--help"] || args == ["frames", "help"] {
                if forceJSON { try emit(["ok": true, "result": FrameCommands.guide]) }
                else { print(FrameCommands.help) }
                return
            }
            if args == ["help", "examples"] {
                if forceJSON { try emit(["ok": true, "result": ScenarioHelp.overviewGuide]) }
                else { print(ScenarioHelp.overviewHelp) }
                return
            }
            if args.count == 2, args.first == "help", let example = ScenarioHelp.matching(args[args.index(after: args.startIndex)]) {
                if forceJSON { try emit(["ok": true, "result": ScenarioHelp.guide(for: example)]) }
                else { print(example.text) }
                return
            }
            if args.first == "help" {
                let query = args.dropFirst()
                if query == ["--all"] {
                    try emit(["ok": true, "result": CommandInventory.allPayload()])
                    return
                }
                guard let spec = CommandInventory.match(query) else {
                    throw CLIError.usage("Unknown command. Run lutty-cli help.")
                }
                try emit(["ok": true, "result": CommandInventory.entry(for: spec)])
                return
            }
            if args == ["capabilities"] {
                try emit(["ok": true, "result": ["commands": Command.all.map {
                    ["command": $0.id, "status": $0.status, "usage": $0.usage]
                }, "frames": FrameCommands.features, "presets": try json(Preset.all),
                    "unifyStyles": UnifyStyle.allCases.map { ["id": $0.rawValue, "title": $0.title, "icon": $0.icon] },
                    "frameProcessing": try json(FrameProcessingCapabilities.probe())]])
                return
            }
            let legacyStyleAlias = args.first == "style" ? "look " + (args.dropFirst().first ?? "") : nil
            if let spec = Command.match(args) ?? legacyStyleAlias.flatMap({ Command.byID[$0] }) {
                let operands = args.dropFirst(spec.nameWords)
                if operands == ["--help"] { print(spec.usage); return }
                let invocation = try Invocation(spec, tokens: operands)
                if spec.id == "preview" {
                    guard let port = UInt16(invocation["port"] ?? "0"), port != 0 || invocation["port"] == nil else {
                        throw CLIError.usage(spec.usage)
                    }
                    let site = URL(fileURLWithPath: WorkspaceState.path(invocation.arguments[0]))
                    let server = try await SitePreview.start(site, port: port)
                    defer { server.stop() }
                    if invocation["no-open"] == nil { NSWorkspace.shared.open(server.url) }
                    try emit(["ok": true, "result": ["url": server.url.absoluteString]])
                    if !forceJSON { FileHandle.standardError.write(Data("Press Control-C to stop the preview.\n".utf8)) }
                    await server.waitUntilStopped()
                    return
                }
                if spec.status == "planned" { throw CLIError.pending(spec.id.replacingOccurrences(of: " ", with: ".")) }
                let result = try await run(invocation, workspace: workspace, project: project)
                var response: [String: Any] = ["ok": true, "result": result]
                if await ProjectWorkspaceBridge.readLastSaved {
                    response["note"] = "This project is open in Lutty. This is what was last saved."
                }
                if let warning = await ProjectWorkspaceBridge.historyWriteWarning {
                    response["warning"] = warning
                }
                try emit(response)
                return
            }
            if let spec = legacy.first(where: { $0.usage.split(separator: " ").first.map(String.init) == args.first }) {
                if args.dropFirst() == ["--help"] { print(spec.usage); return }
                human = !forceJSON
                let invocation = try Invocation(spec, tokens: args.dropFirst())
                let result = try await direct(invocation, export: args.first == "export")
                if human, let path = result["output"] as? String { print(path) }
                else { try emit(["ok": true, "result": result]) }
                return
            }
            throw CLIError.usage("Unknown command. Run lutty-cli help.")
        } catch {
            let cliError = ProjectWorkspaceBridge.mapProjectError(error)
            let details = cliError.details
            if human {
                FileHandle.standardError.write(Data("lutty-cli: \(details.1)\n".utf8))
            } else if case .partialFailure(let code, let message, let resultData) = cliError,
                      let resultObject = try? JSONSerialization.jsonObject(with: resultData) {
                try? emit([
                    "ok": false,
                    "error": ["code": code, "message": message],
                    "result": resultObject,
                ])
            } else if case .structuredFailure(let code, let message, let errorData) = cliError,
                      var errorObject = (try? JSONSerialization.jsonObject(with: errorData)) as? [String: Any] {
                errorObject["code"] = errorObject["code"] ?? code
                errorObject["message"] = errorObject["message"] ?? message
                try? emit([
                    "ok": false,
                    "error": errorObject,
                ])
            } else {
                try? emit(["ok": false, "error": ["code": details.0, "message": details.1]])
            }
            exit(details.2)
        }
    }

    static func help() -> String {
        let commands = Command.all.map { "  \($0.usage)  [\($0.status)]" }.joined(separator: "\n")
        return """
        Usage: lutty-cli [--json] [--project PATH.luttyproj | --workspace FILE] COMMAND
        3D — run lutty-cli help spatial for project sessions, reconstruction and export.
        Find Frames — run lutty-cli help frames for subtitle search, smart picks, still extraction, styles and LUTs.
        Worked examples — run lutty-cli help examples, or lutty-cli help \(ScenarioHelp.topicList).
        Use capabilities for the versioned command and preset inventory.
        Use help COMMAND or help --all for machine-readable command details.
        State commands require --project PATH.luttyproj or an explicit --workspace FILE.

        \(commands)

        Direct commands (no workspace):
        \(legacy.map { "  " + $0.usage }.joined(separator: "\n"))
        """
    }

    static func emit(_ fields: [String: Any]) throws {
        var envelope = fields
        envelope["version"] = 1
        let data = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }

    static func direct(_ command: Invocation, export: Bool) async throws -> [String: Any] {
        let source = WorkspaceState.path(command.arguments[0])
        let output = WorkspaceState.path(command.arguments[1])
        let file = URL(fileURLWithPath: source)
        try Render.requireNewFile(URL(fileURLWithPath: output))
        var grade = Grade()
        guard command["slog3"] == nil || command["input"] == nil else {
            throw CLIError.usage("Use either --slog3 or --input.")
        }
        if command["slog3"] != nil {
            guard GradeEngine.isVideo(file) else { throw CLIError.usage("--slog3 requires a video.") }
            grade.input = .slog3Cine
        } else if let name = command["input"] {
            let profile = try command.choice(name, from: InputProfile.allCases.map(\.cliName), label: "input")
            let input = InputProfile(cliName: profile) ?? .display
            guard input.supported(for: file) == input else {
                throw CLIError.usage("\(file.itemName) cannot use the \(profile) input.")
            }
            grade.input = input
        } else {
            // The default the app opens the file with: a video's camera log tag (Apple Log), then the sample names.
            await PreviewMedia.CameraLogTags.shared.inspect(file)
            grade.input = PreviewMedia.defaultInput(for: file, inherited: nil)
        }
        if let lut = command["lut"] { grade.look = try Cube(file: URL(fileURLWithPath: lut)) }
        let render = Render()
        if export && GradeEngine.isVideo(file) {
            guard URL(fileURLWithPath: output).pathExtension.lowercased() == "mp4" else {
                throw CLIError.usage("Video exports use .mp4.")
            }
            try await render.engine.exportVideo(from: file, with: grade, to: URL(fileURLWithPath: output))
            return ["output": output, "preset": "prototype"]
        }
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let frame = try await render.frame(source, at: time, grade: grade)
        let image = render.graded(frame, with: grade)
        try render.write(image, to: output)
        return render.stillResult(image, file: output, time: frame.time)
    }

    static func loadShortcutProfile(_ path: String) throws -> ShortcutProfile {
        let data = try Data(contentsOf: URL(fileURLWithPath: WorkspaceState.path(path)))
        do { return try JSONDecoder().decode(ShortcutProfile.self, from: data) }
        catch { throw CLIError.usage("Invalid shortcut profile: \(error.localizedDescription)") }
    }

    static func run(_ command: Invocation, workspace: String?, project: String? = nil) async throws -> Any {
        let action = command.command.id
        if ["automation validate", "automation apply", "automation run", "automation dry-run"].contains(action),
           command["saved"] == nil, let path = command.arguments.first,
           let recipe = try? SpatialRecipe.read(URL(fileURLWithPath: WorkspaceState.path(path))) {
            guard Set(command.options.keys).isSubset(of: ["file", "dry-run"]) else {
                throw CLIError.usage("A 3D recipe takes only --file FOLDER_OR_MOVIE and optional --dry-run.")
            }
            if action == "automation validate" || action == "automation dry-run" || command["dry-run"] != nil {
                return ["kind": "3D", "name": recipe.name, "views": recipe.count,
                        "input": recipe.needsMovie ? "movie" : "folder", "changes": "New 3D session"]
            }
            guard let project, let input = command["file"] ?? command.arguments.dropFirst().first,
                  command.arguments.count == 1 || command["file"] == nil,
                  let spec = Command.byID["spatial replay"] else {
                throw CLIError.usage("Use --project PATH and automation apply RECIPE --file FOLDER_OR_MOVIE.")
            }
            let replay = try Invocation(spec, tokens: [path, input][...])
            return try await ProjectWorkspaceBridge.run(replay, projectPath: project)
        }
        if command.command.id.hasPrefix("spatial "), project == nil {
            throw CLIError.usage("Provide --project PATH.luttyproj for 3D work.")
        }
        if command.command.id.hasPrefix("frames ") {
            return try await FrameCommands.run(command, workspace: workspace, project: project)
        }
        if command.command.id.hasPrefix("collection ") {
            return try await CollectionCommands.run(command, project: project)
        }
        if command.command.id == "draft prepare" {
            guard project == nil, workspace == nil else {
                throw CLIError.usage("\(command.command.id) does not take --project or --workspace.")
            }
            return try await DraftPrepareCommands.run(command)
        }
        if command.command.id.hasPrefix("clips ") {
            return try await ClipCommands.run(command, project: project)
        }
        if command.command.id.hasPrefix("draft ") {
            guard project == nil, workspace == nil else {
                throw CLIError.usage("\(command.command.id) does not take --project or --workspace.")
            }
            return try await DraftCommands.run(command)
        }
        if command.command.id.hasPrefix("project ") {
            if ProjectCommands.directCommandIDs.contains(command.command.id) {
                guard project == nil, workspace == nil else {
                    throw CLIError.usage("\(command.command.id) does not take --project or --workspace.")
                }
                return try await ProjectCommands.runDirect(command)
            }
            guard let project else {
                throw CLIError.usage("Provide --project PATH.luttyproj before \(command.command.id).")
            }
            return try await ProjectCommands.runWithProject(command, projectPath: project)
        }
        if command.command.id.hasPrefix("shared ") {
            return try await SharedCommands.run(command, project: project)
        }
        if let project {
            let id = command.command.id
            if !isGlobalOnlyCommand(id) {
                return try await ProjectWorkspaceBridge.run(command, projectPath: project)
            }
        }
        if command.command.id.hasPrefix("generate ") {
            return try await GenerationCommands.run(command, workspace: workspace)
        }
        if command.command.id.hasPrefix("unify ") {
            return try await UnifyCommands.run(command, workspace: workspace)
        }
        if command.command.id.hasPrefix("record ") {
            return try await RecordCommands.run(command, workspace: workspace)
        }
        if command.command.id.hasPrefix("camera ") {
            return try await CameraCommands.run(command, workspace: workspace)
        }
        if command.command.id.hasPrefix("photos ") {
            return try await PhotosCommands.run(command)
        }
        if command.command.id.hasPrefix("settings ") {
            return try SettingsCommands.run(command)
        }
        if command.command.id.hasPrefix("composite ") {
            return try await CompositeCommands.run(command, workspace: workspace)
        }
        if command.command.id.hasPrefix("stream ") {
            return try StreamCommands.run(command, workspace: workspace)
        }
        if command.command.id.hasPrefix("export sets ") {
            return try ExportSetCommands.run(command)
        }
        if command.command.id.hasPrefix("export presets ") {
            return try ExportPresetCommands.run(command)
        }
        switch command.command.id {
        case "text presets":
            return TextPreset.allCases.map { ["id": $0.rawValue, "name": $0.title, "kind": $0.kind.rawValue] }
        case "audio presets":
            let curves = AudioEQPreset.allCases.map { preset in
                ["id": preset.rawValue, "name": preset.title,
                 "gains": Dictionary(uniqueKeysWithValues: zip(AudioEdits.EQBand.allCases.map(\.settingsKey), preset.gains))] as [String: Any]
            }
            // One name that sets more than the equaliser, as the Audio tab's Clearer Speech button does.
            return curves + [["id": "clearer-speech", "name": "Clearer Speech",
                              "sets": ["normalizeLoudness", "voiceMode", "podcast"]]]
        case "shortcuts list":
            let profile = try command["profile"].map(loadShortcutProfile) ?? ShortcutProfile()
            let problems = profile.validationProblems()
            if !problems.isEmpty { throw CLIError.usage(problems.joined(separator: "\n")) }
            if let page = command["page"] {
                let state = try workspace.map {
                    try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: WorkspaceState.path($0)))
                } ?? WorkspaceState()
                return try AdditionalCommands.shortcutGuide(command, page: page, profile: profile, state: state)
            }
            let actions: [[String: Any]] = ShortcutAction.allCases.map { action in
                ["id": action.rawValue, "name": action.title, "scope": action.scope.rawValue,
                 "bindings": profile.bindings(for: action).map(\.display)]
            }
            return ["version": profile.version, "actions": actions]
        case "shortcuts validate":
            let profile = try loadShortcutProfile(command.arguments[0])
            let problems = profile.validationProblems()
            return ["version": profile.version, "valid": problems.isEmpty, "problems": problems]
        case "shortcuts export":
            let profile = try command["profile"].map(loadShortcutProfile) ?? ShortcutProfile()
            let problems = profile.validationProblems()
            guard problems.isEmpty else { throw CLIError.usage(problems.joined(separator: "\n")) }
            let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
            try Render.requireNewFile(output)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(profile).write(to: output, options: .withoutOverwriting)
            return ["output": output.path, "version": profile.version]
        case "palette search":
            let state = try workspace.map {
                try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: WorkspaceState.path($0)))
            } ?? WorkspaceState()
            return try AdditionalCommands.paletteSearch(command, state: state)
        case "models list": return try await ModelCommands.list(command)
        case "models fetch": return try await ModelCommands.fetch(command)
        case "models remove": return try await ModelCommands.remove(command)
        case "models verify": return try await ModelCommands.verify(command)
        case "analysis status", "analysis clear", "analysis resume", "analysis run-now":
            return try await AnalysisCommands.run(command)
        case "shots detect": return try await ShotCommands.detect(command)
        case "export formats": return try json(MediaFormats.capabilities)
        case "auto bias list", "auto bias set", "auto bias remove":
            return try AutoBiasCommands.preferences(command)
        case "style methods":
            let methods: [[String: Any]] = StyleAutoMethod.allCases.map { method in
                ["id": method.rawValue, "name": method.title, "summary": method.summary,
                 "controls": StyleAutoControl.allCases.filter(method.controls.contains).map(\.rawValue)]
            }
            return ["default": StyleAutoMethod.standard.rawValue, "methods": methods,
                    "controls": StyleAutoControl.allCases.map(\.rawValue),
                    "groups": ["all", "tone", "color", "temperature"]] as [String: Any]
        case "recipe list", "recipe show", "recipe rename", "recipe remove":
            return try RecipeLibraryCommands.run(command)
        case "automation list":
            return ["workflows": try AutomationCommands.savedWorkflows(at: command["library"]).map(AutomationCommands.describe)]
        case "automation inspect":
            let workflow = try AutomationCommands.resolve(command.arguments[0], saved: true, libraryPath: command["library"])
            return ["summary": AutomationCommands.describe(workflow), "workflow": try json(workflow)]
        case "automation export":
            let workflow = try AutomationCommands.resolve(command.arguments[0], saved: true, libraryPath: command["library"])
            return try AutomationCommands.exportSaved(workflow, to: command.arguments[1])
        case "automation validate":
            let workflow = try AutomationCommands.resolve(command.arguments[0], saved: command["saved"] != nil,
                                                           libraryPath: command["library"])
            return AutomationCommands.describe(workflow)
        case "automation graph inspect":
            return try AutomationCommands.inspectGraph(command)
        case "automation graph templates":
            return try AutomationCommands.graphTemplates()
        case "automation graph set":
            return try AutomationCommands.setGraph(command)
        case "export presets": return try ExportPresetCommands.list(command)
        case "export preset": return try ExportPresetCommands.show(command)
        case "export inspect": return try await DeliveryCommands.inspect(command, workspace: workspace)
        case "tutorial list", "tutorial show", "tutorial check", "tutorial verify": return try TutorialCommands.run(command)
        case "docs generate": return try DocsCommands.run(command)
        case "updates list", "updates show": return try UpdatesCommands.run(command)
        case "ui screenshot": return try await Screenshot.capture(command)
        case "ui action":
            let state: WorkspaceState? = if let workspace { try await WorkspaceLock.acquire(workspace).load() } else { nil }
            return try await AdditionalCommands.uiAction(command, state: state)
        default: break
        }
        guard let workspace else { throw CLIError.usage("Provide --workspace FILE before the command.") }
        let id = command.command.id
        if id == "media places", command["resolve"] != nil, command["clear"] != nil {
            throw CLIError.usage("Use either --resolve or --clear, not both.")
        }
        if id == "export wait" {
            let seconds = try command.number(command["seconds"] ?? "30", in: 0...86_400, label: "seconds")
            let path = WorkspaceState.path(workspace)
            let waited = try await ExportQueue.wait(path, ids: command.arguments, seconds: seconds)
            let (jobs, outputs) = verifyExportJobs(waited)
            let payload: Any
            if jobs.count == 1 {
                payload = try json(jobs[0])
            } else {
                payload = [
                    "jobs": try json(jobs),
                    "outputs": outputs,
                    "failures": jobs.filter { $0.status == "failed" }.count,
                ] as [String: Any]
            }
            if let failure = try exportFailureError(for: jobs, result: payload, allowInProgress: true) {
                throw failure
            }
            return payload
        }
        let path = WorkspaceState.path(workspace)
        if isReadOnlySnapshot(command) {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            return try await WorkspaceOperation(command: command, state: snapshot).run().0
        }
        let batchExport = id == "export batch" || id == "automation run"
        // Read streamed input before acquiring the workspace lock. A manifest producer
        // may itself need the workspace (for example, to list the current selection).
        let file = id.hasPrefix("automation ") ? command["file"] : nil
        let source = command["files-from"]
        guard [source, file, command["scope"]].compactMap({ $0 }).count <= 1 else {
            throw CLIError.usage("Choose one of --files-from, --file, or --scope.")
        }
        let manifest = try source.map(BatchInput.paths(from:)) ?? file.map { [WorkspaceState.path($0)] }
        if id == "automation dry-run" || (id == "export carousel" && command["dry-run"] != nil) {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            return try await WorkspaceOperation(command: command, state: snapshot, manifestFiles: manifest).run().0
        }
        if id == "media info" || id == "export plan" || id == "automation preview" ||
            (id == "view layout" && command["inspector-width"] == nil) || id == "audio waveform" ||
            (batchExport && command["dry-run"] != nil) {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            return try await WorkspaceOperation(command: command, state: snapshot, manifestFiles: manifest).run().0
        }
        if id == "media cull auto-pick" || id == "media cull suggest" || id == "media cull reject-flagged" {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            try await CullCommands.warmCache(command, state: snapshot)
        }
        if id == "media versions", !MediaVersionsCommands.isReadOnly(command) {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            try await MediaVersionsCommands.warmCache(command, state: snapshot)
        }
        if id == "media moments keep-only", command["dry-run"] == nil {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            try await MomentCommands.warmCache(command, state: snapshot)
        }
        var shotMatchWarm: ShotMatchCacheWarmResult?
        if id == "grade match apply", command["dry-run"] == nil, command["no-cache"] == nil {
            let snapshot = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: path))
            shotMatchWarm = try await WorkspaceOperation(command: command, state: snapshot).warmShotMatchCache()
        }
        let isQueuedExport = (id == "export run" || id == "export quick" || id == "export split"
            || id == "export carousel" || batchExport) && command["dry-run"] == nil
        let result: Any
        var pendingAnalysis: (state: WorkspaceState, candidates: [String])?
        do {
            let lock = try await WorkspaceLock.acquire(path)
            if id == "workspace init" {
                try Render.requireNewFile(lock.url)
                try lock.save(WorkspaceState())
                return ["workspace": lock.url.path]
            }
            let state = try lock.load()
            let operation = WorkspaceOperation(
                command: command,
                state: state,
                manifestFiles: manifest,
                shotMatchWarm: shotMatchWarm
            )
            let (output, update) = try await operation.run()
            if var update {
                if !id.hasPrefix("history "), command["dry-run"] == nil {
                    try WorkspaceHistory.recording(command: command, output: output, before: state, after: &update)
                }
                try lock.save(update)
                if ["media open", "media add", "media drop"].contains(id) {
                    let candidates = WorkspaceOperation.folderAnalysisCandidates(
                        command: command,
                        before: state,
                        after: update
                    )
                    if !candidates.isEmpty {
                        pendingAnalysis = (update, candidates)
                    }
                }
            }
            result = output
        }
        if let pendingAnalysis, var response = result as? [String: Any] {
            let urls = pendingAnalysis.candidates.map { URL(fileURLWithPath: $0) }
            let runner = FolderAnalysisRunner(cache: AnalysisCache.shared)
            let report = await runner.run(
                urls: urls,
                inputProfileForURL: CullCommands.inputProfileResolver(for: urls, state: pendingAnalysis.state)
            )
            response["analysis"] = try json(report)
            return response
        }
        if id == "export retry" { try ExportQueue.kick(path) }
        if isQueuedExport, let response = result as? [String: Any],
           let ids = (response["jobs"] as? [[String: Any]])?.compactMap({ $0["id"] as? String }), !ids.isEmpty {
            try ExportQueue.kick(path)
            if command["enqueue"] == nil {
                return try await completeQueuedExport(
                    command: command,
                    id: id,
                    workspacePath: path,
                    response: response,
                    jobIDs: ids
                )
            }
            // Some jobs can fail before they are queued, such as a set member with settings that don't work.
            let failed = (response["jobs"] as? [[String: Any]] ?? []).filter { $0["status"] as? String == "failed" }
            if !failed.isEmpty {
                let reason = failed.lazy.compactMap { $0["error"] as? String }.first ?? "The export settings don’t work."
                throw CLIError.partialFailure("E_EXPORT", "\(failed.count) of \(ids.count) exports failed: \(reason)",
                                              try JSONSerialization.data(withJSONObject: response))
            }
        }
        if id == "export run" || id == "export quick" || id == "export split" || id == "export carousel" || batchExport,
           command["dry-run"] == nil, command["enqueue"] == nil, command["copy"] != nil,
           var response = result as? [String: Any], response["copied"] == nil {
            response["copied"] = false
            return response
        }
        return result
    }

    private static let readOnlySnapshotCommands: Set<String> = [
        "media list",
        "media clock list",
        "spatial list", "spatial inspect", "spatial recipe", "spatial export", "spatial room",
        "media index",
        "media moments analyze",
        "media moments list",
        "picture retouch list",
        "shots grade list",
        "shots grade show",
        "picture show",
        "picture check",
        "picture colour list",
        "text list",
        "look links",
        "style layers list",
        "style custom list",
        "style suggest",
        "mask objects",
        "mask status",
        "mask export",
        "depth status",
        "depth analyze",
        "depth export",
        "timeline inspect",
        "transcript analyze",
        "transcript show",
        "transcript review",
        "transcript export",
        "motion show",
        "fx list",
        "history list",
        "notes get",
        "edit snapshot list",
        "media copy list",
        "audio profile",
        "audio replace list",
        "picture replace list",
        "grade match show",
        "export preflight",
        "export course",
        "media cull analyze",
        "media cull list",
        "media cull brackets",
        "media cull proof",
        "media cull develop",
        "media cull groups",
    ]

    private static let dryRunSnapshotCommands: Set<String> = [
        "look apply",
        "style auto",
        "depth blur",
        "depth haze",
        "edit copy-from",
        "edit enhance",
        "picture set",
        "picture reset",
        "picture colour add",
        "picture curve",
        "picture auto-frame",
        "audio match",
        "audio replace set",
        "audio replace remove",
        "picture replace set",
        "picture replace remove",
        "export quick",
        "export split",
        "grade match apply",
        "grade match set",
        "grade match remove",
        "media cull auto-pick",
        "media cull suggest",
        "media cull reject-flagged",
        "media moments keep-only",
        "media missing relink-folder",
        "shots grade set",
        "shots grade reset",
        "timeline level-dialogue",
    ]

    static func isGlobalOnlyCommand(_ id: String) -> Bool {
        if id.hasPrefix("settings ") || id.hasPrefix("export sets ") || id.hasPrefix("export presets ")
            || id.hasPrefix("models ") || id.hasPrefix("analysis ") || id.hasPrefix("shortcuts ")
            || id.hasPrefix("tutorial ") || id.hasPrefix("updates ") || id.hasPrefix("photos ")
            || id.hasPrefix("shared ") {
            return true
        }
        switch id {
        case "text presets", "audio presets", "shots detect", "export formats",
             "auto bias list", "auto bias set", "auto bias remove", "style methods",
             "recipe list", "recipe show", "recipe rename", "recipe remove",
             "automation list", "automation inspect", "automation export", "automation validate",
             "automation graph inspect", "automation graph templates", "automation graph set",
             "export presets", "export preset", "export inspect", "docs generate", "ui screenshot":
            return true
        default:
            return false
        }
    }

    static func isReadOnlySnapshot(_ command: Invocation) -> Bool {
        let id = command.command.id
        if id.hasPrefix("spatial level-") {
            return ["spatial level-show", "spatial level-recipe", "spatial level-export"].contains(id)
        }
        if readOnlySnapshotCommands.contains(id) || SpatialCommands.tools.contains(where: { $0.id == id }) { return true }
        if command["dry-run"] != nil, dryRunSnapshotCommands.contains(id) { return true }
        switch id {
        case "auto bias save-from":
            return command["apply-here"] == nil
        case "media versions":
            return MediaVersionsCommands.isReadOnly(command)
        case "media places":
            return command["resolve"] == nil && command["clear"] == nil
        case "media search", "media similar":
            return command["select"] == nil
        case "picture retouch find-dust":
            return command["accept"] == nil
        case "picture stabilize":
            return command["status"] != nil
        default:
            return false
        }
    }

    private static func exportOutputExists(_ path: String) -> Bool {
        UnifyObservedFile.regularFile(at: URL(fileURLWithPath: path)).map { $0.size > 0 } ?? false
    }

    static func verifyExportJobs(_ jobs: [WorkspaceState.Job]) -> (jobs: [WorkspaceState.Job], outputs: [String]) {
        var verified: [WorkspaceState.Job] = []
        verified.reserveCapacity(jobs.count)
        var writtenOutputs: [String] = []
        for var job in jobs {
            if job.status == "done" {
                let expected: [String]
                if let split = job.carouselSplitOutputs, !split.isEmpty {
                    expected = split
                } else {
                    expected = [job.output]
                }
                let missing = expected.filter { !exportOutputExists($0) }
                if missing.isEmpty {
                    writtenOutputs.append(contentsOf: expected)
                } else {
                    job.status = "failed"
                    job.error = missing.count == 1
                        ? "The exported file is missing: \(missing[0])."
                        : "\(missing.count) exported files are missing (first: \(missing[0]))."
                }
            }
            verified.append(job)
        }
        return (verified, writtenOutputs)
    }

    static func exportFailureError(
        for jobs: [WorkspaceState.Job],
        result: Any,
        allowInProgress: Bool = false,
        pausedVolumes: Set<String>? = nil
    ) throws -> CLIError? {
        let failed = jobs.filter { $0.status == "failed" }
        let cancelled = jobs.filter { $0.status == "cancelled" }
        let unfinished = allowInProgress ? [] : jobs.filter { !["done", "failed", "cancelled"].contains($0.status) }
        guard !failed.isEmpty || !cancelled.isEmpty || !unfinished.isEmpty else { return nil }

        let code = failed.isEmpty && unfinished.isEmpty ? "E_CANCELLED" : "E_EXPORT"
        let firstReason = failed.compactMap { job -> String? in
            let text = job.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }.first
        let anyPaused = unfinished.contains { job in
            job.status == "waiting" && ExportQueue.isPaused(
                output: job.output, retrying: job.spaceRetryVolumes, volumes: pausedVolumes)
        }
        let pausedDetail = "exports to that disk are paused because it was full. Free space and retry the failed job to resume."

        let total = jobs.count
        let message: String
        if total == 1 {
            if !failed.isEmpty {
                message = "1 export failed: \(firstReason ?? "The export did not finish.")"
            } else if !cancelled.isEmpty {
                message = "1 export was cancelled."
            } else if anyPaused {
                message = "1 export did not run: \(pausedDetail)"
            } else {
                message = "1 export did not finish."
            }
        } else if !failed.isEmpty && cancelled.isEmpty && unfinished.isEmpty {
            message = "\(failed.count) of \(total) exports failed: \(firstReason ?? "The export did not finish.")"
        } else if !cancelled.isEmpty && failed.isEmpty && unfinished.isEmpty {
            let verb = cancelled.count == 1 ? "was" : "were"
            message = "\(cancelled.count) of \(total) exports \(verb) cancelled."
        } else if !unfinished.isEmpty && failed.isEmpty && cancelled.isEmpty {
            message = anyPaused
                ? "\(unfinished.count) of \(total) exports did not run: \(pausedDetail)"
                : "\(unfinished.count) of \(total) exports did not finish."
        } else {
            var parts: [String] = []
            if !failed.isEmpty { parts.append("\(failed.count) failed") }
            if !cancelled.isEmpty { parts.append("\(cancelled.count) cancelled") }
            if !unfinished.isEmpty {
                parts.append(anyPaused ? "\(unfinished.count) paused" : "\(unfinished.count) did not finish")
            }
            let summary = "\(failed.count + cancelled.count + unfinished.count) of \(total) exports did not finish (\(parts.joined(separator: ", ")))"
            if let firstReason {
                message = "\(summary): \(firstReason)"
            } else if anyPaused {
                message = "\(summary): \(pausedDetail)"
            } else {
                message = "\(summary)."
            }
        }

        let data = try JSONSerialization.data(withJSONObject: result)
        return .partialFailure(code, message, data)
    }

    static func completeQueuedExport(
        command: Invocation,
        id: String,
        workspacePath: String,
        response: [String: Any],
        jobIDs: [String],
        persistWrittenState: ((_ writtenOutputs: [String], _ latestState: WorkspaceState?) async throws -> Void)? = nil
    ) async throws -> [String: Any] {
        let waited = try await ExportQueue.wait(workspacePath, ids: jobIDs, seconds: nil)
        let (jobs, outputs) = verifyExportJobs(waited)
        var complete = response
        complete["jobs"] = try json(jobs)
        complete["outputs"] = outputs
        complete["failures"] = jobs.filter { $0.status == "failed" }.count
        if var split = complete["carouselSplit"] as? [String: Any] {
            split["outputs"] = outputs
            complete["carouselSplit"] = split
        }
        if var group = complete["group"] as? [String: Any] {
            group["completed"] = jobs.filter { $0.status == "done" }.count
            group["failed"] = jobs.filter { $0.status == "failed" }.count
            group["cancelled"] = jobs.filter { $0.status == "cancelled" }.count
            complete["group"] = group
        }
        // Each job's own warnings, such as a clip too big for WhatsApp, once each.
        let jobWarnings = jobs.flatMap { ($0.metadata?["warnings"] ?? "").split(separator: "\n").map(String.init) }
        if !jobWarnings.isEmpty {
            var all = (complete["warnings"] as? [String]) ?? []
            for line in jobWarnings where !all.contains(line) { all.append(line) }
            complete["warnings"] = all
        }
        let latestState = try? WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: workspacePath))
        var postExportError: Error?
        if let persistWrittenState {
            do {
                try await persistWrittenState(outputs, latestState)
            } catch {
                // The files are written and good. Only `export quick` misses out.
                let reason = ProjectWorkspaceBridge.mapProjectError(error).details.1
                complete["warnings"] = ((complete["warnings"] as? [String]) ?? [])
                    + ["These export settings couldn’t be remembered in the project. \(reason)"]
            }
        }
        do {
            try await finalizeExportHandoff(
                command: command,
                id: id,
                workspacePath: workspacePath,
                jobs: jobs,
                complete: &complete
            )
        } catch {
            postExportError = error
        }
        if let failure = try exportFailureError(
            for: jobs,
            result: complete,
            allowInProgress: false,
            pausedVolumes: latestState?.pausedExportVolumes
        ) {
            throw failure
        }
        if let postExportError {
            let mapped = ProjectWorkspaceBridge.mapProjectError(postExportError).details
            let data = try JSONSerialization.data(withJSONObject: complete)
            throw CLIError.partialFailure(mapped.0, mapped.1, data)
        }
        return complete
    }

    static func finalizeExportHandoff(
        command: Invocation,
        id: String,
        workspacePath: String,
        jobs: [WorkspaceState.Job],
        complete: inout [String: Any]
    ) async throws {
        let wantsCover = command["export-cover"] != nil
        let wantsCaption = command["write-caption"] != nil
        let wantsCopy = command["copy"] != nil
        guard wantsCover || wantsCaption || wantsCopy else { return }
        let doneJobs = jobs.filter { $0.status == "done" }
        if wantsCover || wantsCaption, !doneJobs.isEmpty {
            let state = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: workspacePath))

            if wantsCover {
                var coverPaths: [String] = []
                var coverWarnings: [String] = []
                for job in doneJobs {
                    let sourceURL = URL(fileURLWithPath: job.file)
                    guard GradeEngine.isVideo(sourceURL) else { continue }
                    let recipe = job.recipe
                    let decision = recipe?.decision ?? state.decision(job.file)
                    let libraryURLs = (recipe?.library ?? state.styleURLs.map(\.path)).map { URL(fileURLWithPath: $0) }
                    var grade = try decision.grade(library: libraryURLs)
                    grade.textTokenContext = recipe?.tokenContext
                    let coverDest = ReelCover.coverDestination(for: URL(fileURLWithPath: job.output))
                    let exported = try await ReelCover.exportCover(
                        from: sourceURL,
                        grade: grade,
                        to: coverDest,
                        preset: recipe?.preset ?? "instagram-reel",
                        aspect: recipe?.aspect ?? "keep",
                        includeLocation: (recipe?.location ?? "omit") == "include",
                        settings: recipe?.settings ?? [:]
                    )
                    coverPaths.append(exported.destination.path)
                    coverWarnings.append(contentsOf: exported.warnings)
                }
                if coverPaths.count == 1 {
                    complete["coverOutput"] = coverPaths[0]
                }
                if !coverPaths.isEmpty {
                    complete["coverOutputs"] = coverPaths
                }
                if !coverWarnings.isEmpty {
                    var existing = (complete["warnings"] as? [String]) ?? []
                    existing.append(contentsOf: coverWarnings)
                    complete["warnings"] = existing
                }
            }

            if wantsCaption {
                let isCarousel = id == "export carousel" || (id == "export batch" && command["carousel"] != nil)
                if isCarousel {
                    let firstCaption = state.postNotes(for: doneJobs[0].file).caption
                    let slideAlts = jobs.enumerated().compactMap { offset, job -> (index: Int, altText: String)? in
                        guard job.status == "done" else { return nil }
                        return (index: offset + 1, altText: state.postNotes(for: job.file).altText)
                    }
                    if let text = PostNotes.carouselSidecarText(caption: firstCaption, slideAltTexts: slideAlts) {
                        let dirPath = (complete["directory"] as? String)
                            ?? URL(fileURLWithPath: doneJobs[0].output).deletingLastPathComponent().path
                        let target = URL(fileURLWithPath: dirPath, isDirectory: true).appending(path: "caption.txt")
                        if let written = try PostNotes.writeSidecar(text: text, beside: target) {
                            complete["captionSidecar"] = written.path
                            complete["captionSidecars"] = [written.path]
                        }
                    }
                } else if id == "export split" {
                    let dirPath = (complete["directory"] as? String)
                        ?? URL(fileURLWithPath: doneJobs[0].output).deletingLastPathComponent().path
                    let target = URL(fileURLWithPath: dirPath, isDirectory: true).appending(path: "caption.txt")
                    if let written = try PostNotes.writeSidecar(state.postNotes(for: doneJobs[0].file), beside: target) {
                        complete["captionSidecar"] = written.path
                        complete["captionSidecars"] = [written.path]
                    }
                } else {
                    struct SidecarKey: Hashable {
                        let source: String
                        let directory: String
                        let stem: String
                    }
                    var writtenKeys: Set<SidecarKey> = []
                    var writtenPaths: [String] = []
                    for job in doneJobs {
                        let destination = URL(fileURLWithPath: job.output)
                        let isSplit = job.carouselSplitOutputs?.isEmpty == false
                        let target = isSplit
                            ? destination.deletingLastPathComponent().appending(path: "caption.txt")
                            : destination
                        let key = SidecarKey(
                            source: URL(fileURLWithPath: job.file).standardizedFileURL.path,
                            directory: target.deletingLastPathComponent().standardizedFileURL.path,
                            stem: isSplit ? "caption" : target.deletingPathExtension().lastPathComponent
                        )
                        guard writtenKeys.insert(key).inserted else { continue }
                        if let written = try PostNotes.writeSidecar(state.postNotes(for: job.file), beside: target) {
                            writtenPaths.append(written.path)
                        }
                    }
                    if writtenPaths.count == 1 {
                        complete["captionSidecar"] = writtenPaths[0]
                    }
                    if !writtenPaths.isEmpty {
                        complete["captionSidecars"] = writtenPaths
                    }
                }
            }
        }

        if wantsCopy {
            guard !jobs.isEmpty, jobs.allSatisfy({ $0.status == "done" }) else {
                complete["copied"] = false
                return
            }
            let urls: [URL] = jobs.flatMap { job -> [URL] in
                if let split = job.carouselSplitOutputs, !split.isEmpty {
                    return split.map { URL(fileURLWithPath: $0) }
                }
                return [URL(fileURLWithPath: job.output)]
            }
            let pasteboard: NSPasteboard = if let name = ProcessInfo.processInfo.environment["LUTTY_PASTEBOARD"], !name.isEmpty {
                NSPasteboard(name: NSPasteboard.Name(name))
            } else {
                .general
            }
            let copied = DeskClipboard.copy(urls, to: pasteboard)
            complete["copied"] = copied
            if copied {
                complete["copiedFiles"] = urls.map(\.path)
            }
        }
    }
}
