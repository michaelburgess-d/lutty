import Foundation
import LuttyProject

/// Machine-readable command inventory generated directly from `Command.all` and the CLI's
/// existing read-only and project-kind routing rules.
enum CommandInventory {
    enum ChangeScope: String {
        case none
        case edits
        case depends
    }

    /// Stable CLI error codes (`E_*`) returned in error envelopes.
    static let errorCodes: [String] = [
        "E_AMBIGUOUS_AUDIO_TRACK",
        "E_ANALYSIS_CACHE",
        "E_ANALYSIS_EMPTY",
        "E_AUDIO",
        "E_AUDIO_MATCH",
        "E_AUTOMATION",
        "E_CAMERA",
        "E_CAMERA_BUSY",
        "E_CAMERA_IGNORED",
        "E_CAMERA_SETTING",
        "E_CANCELLED",
        "E_CARD",
        "E_CLIPS",
        "E_COLLECTION",
        "E_COLOUR",
        "E_COMPOSITE",
        "E_DEVICE",
        "E_DISCONNECTED",
        "E_DISK_SPACE",
        "E_EXISTS",
        "E_EXPORT",
        "E_FX",
        "E_GENERATION",
        "E_GENERATION_BUDGET",
        "E_GENERATION_KEY",
        "E_HISTORY",
        "E_INVALID",
        "E_IO",
        "E_IPHONE",
        "E_IPHONE_LOCKED",
        "E_LOOK",
        "E_MEDIA",
        "E_MODEL_CHECKSUM",
        "E_MODEL_IN_USE",
        "E_MODEL_MISSING",
        "E_MODEL_NOT_FOUND",
        "E_MODEL_NOT_REMOVABLE",
        "E_MODEL_OFFLINE",
        "E_MODEL_RUNTIME",
        "E_MODEL_UNSAFE_PATH",
        "E_MODEL_UNSUPPORTED",
        "E_MODEL_UNTRUSTED_HOST",
        "E_MOMENT",
        "E_NETWORK",
        "E_NOT_FOUND",
        "E_NOT_IMPLEMENTED",
        "E_NOT_SET_UP",
        "E_NO_CAMERA",
        "E_NO_HISTORY",
        "E_NO_IPHONE",
        "E_NO_PHOTO",
        "E_NO_SPEECH",
        "E_OPERATION",
        "E_PERMISSION",
        "E_PHOTOS",
        "E_PHOTOS_ACCESS",
        "E_PLACES",
        "E_PLAYBACK",
        "E_PORT",
        "E_PRIVACY_CHECK",
        "E_PROJECT",
        "E_PROJECT_KIND_MISMATCH",
        "E_PROJECT_LOCKED",
        "E_PROJECT_SECURITY",
        "E_PROJECT_UNSUPPORTED",
        "E_RECORD",
        "E_RECORDING",
        "E_RETOUCH",
        "E_RETOUCH_SOURCE",
        "E_SCREENSHOT",
        "E_SHOT_MATCH",
        "E_SHUTTER",
        "E_TEXT",
        "E_TIMEOUT",
        "E_TUTORIAL_CHECK",
        "E_UI",
        "E_UNIFY",
        "E_USAGE",
        "E_WORKSPACE",
    ]

    private static let allProjectKindNames = ProjectKind.allCases.map(\.cliName)
    private static let probeManifests: [(cliName: String, manifest: ProjectManifest)] = ProjectKind.allCases.map {
        ($0.cliName, ProjectManifest(name: "", kind: $0))
    }

    private static let readOnlyProjectCommands: Set<String> = [
        "project info",
        "project tabs list",
        "project media status",
        "project validate",
        "project export",
    ]

    private static let readOnlyCameraCommands: Set<String> = [
        "camera help",
        "camera detect",
        "camera status",
        "camera card days",
        "camera card list",
        "camera card pull",
        "camera card thumbnail",
        "camera looks list",
        "camera receive",
        "camera receive status",
    ]

    private static let optionDependentCameraCommands: Set<String> = [
        "camera settings",
        "camera looks bake",
        "camera live",
    ]

    private static let mutatingGlobalCommands: Set<String> = [
        "settings set",
        "settings reset",
        "settings import",
        "export presets save",
        "export presets rename",
        "export presets remove",
        "export sets save",
        "export sets remove",
        "models fetch",
        "models remove",
        "analysis clear",
        "analysis resume",
        "analysis run-now",
        "auto bias set",
        "auto bias remove",
        "recipe rename",
        "recipe remove",
        "shared open",
        "shared remove",
    ]

    /// Commands that leave the project alone, so they need no lock on it, but change something else Lutty keeps.
    private static let savesOutsideTheProject: Set<String> = [
        "auto bias save-from",
        "cache clear",
        "record session recover",
        "composite theme save",
        "composite theme rename",
        "composite theme remove",
    ]

    /// Workspace commands whose read-only vs mutating behaviour depends on positional arguments
    /// or option presence inside `WorkspaceOperation`, rather than `isReadOnlyForProject`.
    private static let argumentDependentWorkspaceCommands: Set<String> = [
        "picture geometry",
        "picture variant",
        "workspace defaults",
    ]

    static func match(_ tokens: ArraySlice<String>) -> Command? {
        guard !tokens.isEmpty else { return nil }
        return Command.byID[tokens.joined(separator: " ")]
    }

    static func allPayload() -> [String: Any] {
        [
            "commands": Command.all.map(entry(for:)),
            "errorCodes": errorCodes,
        ]
    }

    static func entry(for command: Command) -> [String: Any] {
        [
            "id": command.id,
            "usage": command.usage,
            "status": command.status,
            "arguments": [
                "min": command.arguments.lowerBound,
                "max": command.arguments.upperBound,
            ] as [String: Int],
            "options": options(for: command),
            "changes": changes(for: command).rawValue,
            "dryRun": command.options["dry-run"] == false,
            "projectKinds": projectKinds(for: command),
        ]
    }

    static func options(for command: Command) -> [[String: Any]] {
        let valueOptionNames = Set(command.options.compactMap { $0.value ? $0.key : nil })
        let choices = allowedValues(in: command.usage, valueOptions: valueOptionNames)
        return command.options.keys.sorted().map { name in
            let takesValue = command.options[name] ?? false
            var row: [String: Any] = [
                "name": name,
                "takesValue": takesValue,
                "repeatable": command.repeatable.contains(name),
            ]
            if takesValue, let allowed = choices[name] {
                row["values"] = allowed
            }
            return row
        }
    }

    static func allowedValues(in usage: String, valueOptions: Set<String>) -> [String: [String]] {
        let tokens = usage.split(separator: " ").map(String.init)
        var result: [String: [String]] = [:]
        var index = 0
        while index < tokens.count {
            let cleaned = stripLeadingWrappers(tokens[index])
            if cleaned.hasPrefix("--") {
                let optionName = String(stripTrailingWrappers(cleaned).dropFirst(2))
                if valueOptions.contains(optionName),
                   result[optionName] == nil,
                   index + 1 < tokens.count {
                    let valueToken = stripTrailingWrappers(tokens[index + 1])
                    if !valueToken.hasPrefix("--"),
                       let choices = parseLiteralChoices(valueToken) {
                        result[optionName] = choices
                    }
                }
            }
            index += 1
        }
        return result
    }

    static func projectKinds(for command: Command) -> [String] {
        let id = command.id
        if ProjectCommands.directCommandIDs.contains(id)
            || id.hasPrefix("draft ")
            || id == "frames treat"
            || id == "workspace init"
            || ProjectWorkspaceBridge.workspaceOnlyExportCommands.contains(id) {
            return []
        }
        if id == "project export" { return allProjectKindNames.filter { $0 != ProjectKind.stream.cliName } }
        if LuttyCLI.isGlobalOnlyCommand(id) {
            return allProjectKindNames
        }
        return probeManifests.compactMap { entry in
            do {
                try ProjectWorkspaceBridge.validateCommandKind(id, for: entry.manifest)
                return entry.cliName
            } catch {
                return nil
            }
        }
    }

    static func changes(for command: Command) -> ChangeScope {
        let id = command.id
        if savesOutsideTheProject.contains(id) { return .edits }
        // With no OUTPUT it saves to the recipe library, over any recipe of that name.
        if id == "recipe save" { return .depends }
        if id.hasPrefix("frames ") {
            return .none
        }
        if id.hasPrefix("project ") {
            return readOnlyProjectCommands.contains(id) ? .none : .edits
        }
        if id.hasPrefix("draft ") {
            if id == "draft prepare" { return .depends }
            return id == "draft list" ? .none : .edits
        }
        if id.hasPrefix("collection ") {
            return ["collection list", "collection show", "collection search", "collection export", "collection proof"]
                .contains(id) ? .none : .edits
        }
        if id.hasPrefix("unify ") || id.hasPrefix("stream ") || id == "palette search" || id == "ui action" {
            return .none
        }
        if id.hasPrefix("composite ") {
            // Catalog and read-only theme queries need no project at all.
            if id == "composite layouts" || id == "composite layout style list"
                || CompositeThemeCommands.readOnlyStoreCommandIDs.contains(id) {
                return .none
            }
            return ProjectWorkspaceBridge.readOnlyCompositeCommands.contains(id) ? .none : .edits
        }
        if id.hasPrefix("record ") {
            if id == "record attach" { return .edits }
            if id == "record quick" || id == "record run" { return .depends }
            return .none
        }
        if id.hasPrefix("generate ") {
            if id == "generate download" || id == "generate cleanup" || id == "generate budget" {
                return .depends
            }
            return id == "generate submit" ? .edits : .none
        }
        if id.hasPrefix("camera ") {
            if optionDependentCameraCommands.contains(id) { return .depends }
            return readOnlyCameraCommands.contains(id) ? .none : .edits
        }
        if LuttyCLI.isGlobalOnlyCommand(id) {
            return mutatingGlobalCommands.contains(id) ? .edits : .none
        }
        if ProjectWorkspaceBridge.workspaceOnlyExportCommands.contains(id) {
            return (id == "export queue" || id == "export wait") ? .none : .edits
        }
        if id == "workspace init" {
            return .edits
        }
        if argumentDependentWorkspaceCommands.contains(id) {
            return .depends
        }
        return probeReadOnlyPredicate(for: command)
    }

    /// Probes `ProjectWorkspaceBridge.isReadOnlyForProject` (which calls `LuttyCLI.isReadOnlySnapshot`)
    /// with a bare invocation and with each non-`--dry-run` option so option-dependent commands report
    /// `depends` and the inventory stays aligned with the real lock/routing decision.
    private static func probeReadOnlyPredicate(for command: Command) -> ChangeScope {
        let bareArgs = Array(repeating: "x", count: command.arguments.lowerBound)
        guard let bare = try? Invocation(command, tokens: bareArgs[...]) else {
            return .depends
        }
        let bareReadOnly = ProjectWorkspaceBridge.isReadOnlyForProject(bare)
        for (option, takesValue) in command.options where option != "dry-run" {
            var tokens = bareArgs
            tokens.append("--\(option)")
            if takesValue {
                tokens.append("x")
            }
            guard let probed = try? Invocation(command, tokens: tokens[...]) else {
                return .depends
            }
            if ProjectWorkspaceBridge.isReadOnlyForProject(probed) != bareReadOnly {
                return .depends
            }
        }
        return bareReadOnly ? .none : .edits
    }

    private static func stripLeadingWrappers(_ token: String) -> String {
        var result = token
        while result.hasPrefix("[") || result.hasPrefix("(") {
            result.removeFirst()
        }
        return result
    }

    private static func stripTrailingWrappers(_ token: String) -> String {
        var result = token
        while true {
            if result.hasSuffix("...") {
                result.removeLast(3)
            } else if result.hasSuffix("]") || result.hasSuffix(")") {
                result.removeLast()
            } else {
                break
            }
        }
        return result
    }

    private static func parseLiteralChoices(_ token: String) -> [String]? {
        guard token.contains("|") else { return nil }
        let parts = token.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        for part in parts {
            guard !part.isEmpty else { return nil }
            for scalar in part.unicodeScalars {
                // Reject uppercase metavariables (e.g. ID|INDEX, AMOUNT|off, smart:KIND) and syntax brackets.
                if (65...90).contains(scalar.value)
                    || scalar == "[" || scalar == "]" || scalar == "(" || scalar == ")" || scalar == "," {
                    return nil
                }
            }
        }
        return parts
    }
}
