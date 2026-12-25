import Foundation
import LuttyCore

enum DocsCommands {
    static func run(_ invocation: Invocation) throws -> Any {
        switch invocation.command.id {
        case "docs generate":
            return try generate(invocation)
        default:
            throw CLIError.usage("Unknown docs command.")
        }
    }

    private static func generate(_ invocation: Invocation) throws -> [String: Any] {
        let kind = try invocation.choice(
            invocation.arguments[0].lowercased(),
            from: ["shortcuts", "settings", "commands"],
            label: "kind"
        )
        let markdown: String
        switch kind {
        case "shortcuts":
            markdown = renderShortcutsReference()
        case "settings":
            markdown = renderSettingsReference()
        case "commands":
            markdown = renderCommandsReference()
        default:
            throw CLIError.usage("Unsupported docs kind '\(kind)'.")
        }

        let data = Data(markdown.utf8)
        if invocation.arguments.count == 2 {
            let outputPath = WorkspaceState.path(invocation.arguments[1])
            let outputURL = URL(fileURLWithPath: outputPath)
            let parent = outputURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: outputURL, options: .atomic)
            return [
                "kind": kind,
                "output": outputURL.path,
                "bytes": data.count,
            ]
        }

        return [
            "kind": kind,
            "markdown": markdown,
            "bytes": data.count,
        ]
    }

    private static func renderShortcutsReference() -> String {
        var lines: [String] = [
            "# Lutty Keyboard Shortcuts Reference",
            "",
            "Generated from `ShortcutAction` (`ShortcutProfile` default bindings).",
            "",
        ]
        for group in ShortcutAction.Group.allCases {
            let actions = ShortcutAction.allCases.filter { $0.group == group }
            guard !actions.isEmpty else { continue }
            lines.append("## \(group.rawValue)")
            lines.append("")
            lines.append("| Action | ID | Default Keys | Scope |")
            lines.append("|---|---|---|---|")
            for action in actions {
                let keys = action.defaults.isEmpty
                    ? "—"
                    : action.defaults.map { "`\(escapeCell($0.display))`" }.joined(separator: ", ")
                lines.append("| \(escapeCell(action.title)) | `\(escapeCell(action.rawValue))` | \(keys) | `\(escapeCell(action.scope.rawValue))` |")
            }
            lines.append("")
        }
        lines += ["## Keys That Can’t Be Changed", "", "| Action | ID | Keys | Where |", "|---|---|---|---|"]
        for key in FixedKey.allCases {
            let keys = key.chords.map { "`\(escapeCell($0.display))`" }.joined(separator: ", ")
            lines.append("| \(escapeCell(key.title)) | `\(key.rawValue)` | \(keys) | \(escapeCell(key.place.title)) |")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func renderSettingsReference() -> String {
        var lines: [String] = [
            "# Lutty Settings Reference",
            "",
            "Generated from `SettingsRegistry`.",
            "",
        ]

        let canonicalOrder = ["interface", "editing", "models", "ai", "privacy", "shortcuts"]
        var grouped: [String: [SettingDescriptor]] = [:]
        for descriptor in SettingsRegistry.all {
            let sectionID = SettingsRegistry.uiSectionID(forKey: descriptor.key, descriptor: descriptor)
            grouped[sectionID, default: []].append(descriptor)
        }

        let extraSections = grouped.keys.filter { !canonicalOrder.contains($0) }.sorted()
        for sectionID in canonicalOrder + extraSections {
            guard let rawDescriptors = grouped[sectionID], !rawDescriptors.isEmpty else { continue }
            let descriptors = rawDescriptors.sorted {
                ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key)
            }
            let sectionTitle = SettingsRegistry.uiSectionTitle(forID: sectionID)
            lines.append("## \(sectionTitle)")
            lines.append("")
            lines.append("| Key | Type | Default | Flags | Summary |")
            lines.append("|---|---|---|---|---|")
            for descriptor in descriptors {
                let defaultText = formatSettingValue(descriptor.defaultValue)
                let flagsText = descriptor.flags.names.isEmpty
                    ? "—"
                    : descriptor.flags.names.map { "`\($0)`" }.joined(separator: ", ")
                lines.append("| `\(escapeCell(descriptor.key))` | `\(escapeCell(descriptor.kind.typeName))` | `\(escapeCell(defaultText))` | \(flagsText) | \(escapeCell(descriptor.summary)) |")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func renderCommandsReference() -> String {
        var lines: [String] = [
            "<!-- Generated by `lutty-cli docs generate commands`. Do not edit by hand; run `Scripts/dev docs` to regenerate. -->",
            "",
            "# Lutty CLI commands",
            "",
            "Generated from `Command.all` in the `lutty-cli` contract. Run `Scripts/dev docs` to regenerate or settle merge conflicts. See [CLI.md](CLI.md) for the protocol, worked examples, and behaviour.",
            "",
        ]
        var grouped: [String: [Command]] = [:]
        for command in Command.all {
            let group = command.id.split(separator: " ", maxSplits: 1).first.map(String.init) ?? command.id
            grouped[group, default: []].append(command)
        }
        for group in grouped.keys.sorted() {
            let commands = grouped[group, default: []].sorted {
                if $0.id != $1.id { return $0.id < $1.id }
                return $0.usage < $1.usage
            }
            lines.append("## \(group)")
            lines.append("")
            for command in commands {
                let usage = command.usage
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                let suffix = command.status == "ready" ? "" : " (\(command.status))"
                lines.append("- `\(usage)`\(suffix)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatSettingValue(_ value: SettingValue) -> String {
        switch value {
        case .bool(let flag): flag ? "true" : "false"
        case .int(let number): String(number)
        case .double(let number): String(number)
        case .string(let text): text.isEmpty ? "\"\"" : text
        case .stringList(let items): items.isEmpty ? "[]" : items.joined(separator: ", ")
        case .null: "null"
        }
    }

    private static func escapeCell(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "\\|")
    }
}
