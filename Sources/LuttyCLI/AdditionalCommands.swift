import Foundation
import LuttyCore

enum AdditionalCommands {
    struct Defaults: Codable {
        var input: String?
        var auto: String?
        var enhance: Bool?
    }

    static func workspace(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        switch command.command.id {
        case "workspace defaults":
            return try defaults(command, state: &state)
        case "workspace recent":
            let paths = state.recentFolders ?? state.folder.map { [$0] } ?? []
            return (paths.map { ["path": $0] }, nil)
        case "workspace relink":
            return try relink(command, state: &state)
        case "debug info":
            return (try debugInfo(command, state: state), nil)
        default:
            throw CLIError.usage("Unsupported workspace command.")
        }
    }

    static func recordFolder(in state: inout WorkspaceState) {
        guard let folder = state.folder else { return }
        var paths = state.recentFolders ?? []
        paths.removeAll { $0 == folder }
        paths.insert(folder, at: 0)
        state.recentFolders = Array(paths.prefix(SettingsStore.shared.int(for: "general.recentFolders.limit")))
        recordMedia(state.files, in: &state)
    }

    static func recordMedia(_ files: [String], in state: inout WorkspaceState) {
        guard !files.isEmpty else { return }
        var defaults = state.folderDefaults?[state.folder ?? ""] ?? Defaults()
        defaults.enhance = nil
        if state.inheritedDefaults == nil { state.inheritedDefaults = [:] }
        for file in files where state.inheritedDefaults?[file] == nil {
            state.inheritedDefaults?[file] = defaults
        }
    }

    static func defaultDecision(_ file: String, state: WorkspaceState) -> Decision {
        var decision = Decision(file: file)
        if let defaults = state.inheritedDefaults?[file] {
            if let input = defaults.input.flatMap(InputProfile.init(rawValue:)) {
                decision.input = input.supported(for: URL(fileURLWithPath: file)).rawValue
            }
            if let auto = defaults.auto { decision.auto = auto }
        }
        return decision
    }

    private static func defaults(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        let key = state.folder ?? ""
        var defaults = state.folderDefaults?[key] ?? Defaults()
        if let input = command["input"] {
            // A folder default applies where the media supports it: log to video, camera RAW to Sony RAW stills.
            let profile = try command.choice(input, from: InputProfile.allCases.map(\.cliName), label: "input")
            defaults.input = InputProfile(cliName: profile)?.rawValue
        }
        if let mode = command["auto"] {
            defaults.auto = try command.choice(mode, from: ["off", "default", "auto", "color", "tone"], label: "Auto mode")
        }
        if let enhance = command["enhance"] {
            guard state.folder != nil else { throw CLIError.usage("Open a folder to set Enhance on open.") }
            defaults.enhance = try command.choice(enhance, from: ["on", "off"], label: "Enhance on open") == "on" ? true : nil
        }
        let result = try json(defaults)
        guard !command.options.isEmpty else { return (result, nil) }
        recordMedia(state.files, in: &state)
        if state.folderDefaults == nil { state.folderDefaults = [:] }
        state.folderDefaults?[key] = defaults
        return (result, state)
    }

    private static func relink(_ command: Invocation, state: inout WorkspaceState) throws -> (Any, WorkspaceState?) {
        let old = try state.item(command.arguments[0])
        let new = WorkspaceState.path(command.arguments[1])
        let url = URL(fileURLWithPath: new)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: new), MediaFiles.isMedia(url),
              GradeEngine.isVideo(url) == GradeEngine.isVideo(URL(fileURLWithPath: old)) else {
            throw CLIError.failed("E_MEDIA", "Use a readable replacement of the same media kind.")
        }
        let result = ["old": old, "new": new]
        guard old != new else { return (result, nil) }
        guard !state.files.contains(new), state.decisions[new] == nil, state.inheritedDefaults?[new] == nil,
              state.momentsByFile?[new] == nil, state.enhanceByFile?[new] == nil,
              state.history?.references(new) != true else {
            throw CLIError.failed("E_MEDIA", "The replacement already has a workspace reference.")
        }

        var defaults = state.inheritedDefaults?.removeValue(forKey: old) ?? Defaults()
        if GradeEngine.isVideo(url), defaults.input == nil {
            // Keep the input the old file defaulted to (its camera tag, stored even while it is missing).
            defaults.input = PreviewMedia.defaultInput(for: URL(fileURLWithPath: old), inherited: nil).rawValue
        }
        if state.inheritedDefaults == nil { state.inheritedDefaults = [:] }
        state.inheritedDefaults?[new] = defaults
        if let decision = state.decisions.removeValue(forKey: old) { state.decisions[new] = decision }
        state.history?.relink(from: old, to: new)
        if let moments = state.momentsByFile?.removeValue(forKey: old) { state.momentsByFile?[new] = moments }
        if let record = state.enhanceByFile?.removeValue(forKey: old) { state.enhanceByFile?[new] = record }
        if let mark = state.marks?.removeValue(forKey: old) { state.marks?[new] = mark }
        state.files = state.files.map { $0 == old ? new : $0 }
        state.dropped = state.dropped.map { $0 == old ? new : $0 }
        state.selected = state.selected.map { $0 == old ? new : $0 }
        if state.current == old { state.current = new }
        return (result, state)
    }

    private static func debugInfo(_ command: Invocation, state: WorkspaceState) throws -> [String: String] {
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        try Render.requireNewFile(output)
        let manager = FileManager.default
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let report: [String: Any] = [
            "version": 1,
            "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "workspace": [
                "mediaCount": state.files.count,
                "missingMediaCount": state.files.count { !manager.fileExists(atPath: $0) },
                "selectionCount": state.selected.count,
                "lookCount": state.looks.count,
                "decisionCount": state.decisions.count,
                "exportJobCount": state.jobs.count,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let folder = try ExportStaging(beside: output, prefix: ".lutty-debug-")
        defer { folder.finish() }
        let staging = folder.url.appending(path: "debug.json")
        try data.write(to: staging, options: .withoutOverwriting)
        try folder.recordWritten(staging)
        try Render.withNewOutput(output) { try folder.publish(staging, to: output) }
        return ["output": output.path]
    }
}
