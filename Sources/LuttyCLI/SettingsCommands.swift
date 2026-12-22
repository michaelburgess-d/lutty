import Darwin
import Foundation
import LuttyCore

enum SettingsCommands {
    static func run(_ command: Invocation, store: SettingsStore = .shared) throws -> Any {
        switch command.command.id {
        case "settings list":
            return try list(command, store: store)
        case "settings get":
            return try get(command, store: store)
        case "settings set":
            return try set(command, store: store)
        case "settings reset":
            return try reset(command, store: store)
        case "settings export":
            return try exportSettings(command, store: store)
        case "settings import":
            return try importSettings(command, store: store)
        default:
            throw CLIError.usage("Unknown settings subcommand '\(command.command.id)'.")
        }
    }

    private static func list(_ command: Invocation, store: SettingsStore) throws -> [String: Any] {
        do {
            try store.checkReadable()
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        let baseDescriptors: [SettingDescriptor]
        if let rawSection = command["section"] {
            guard let matched = SettingsRegistry.descriptors(matchingSectionName: rawSection) else {
                let allowed = SettingSection.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown section '\(rawSection)'. Choose one of: \(allowed).")
            }
            baseDescriptors = matched
        } else {
            baseDescriptors = SettingsRegistry.all.sorted {
                ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key)
            }
        }

        let query = command["search"] ?? ""
        let changedOnly = command["changed"] != nil
        var descriptors = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? baseDescriptors
            : PaletteIndex.searchSettings(query, descriptors: baseDescriptors)
        if changedOnly {
            descriptors = descriptors.filter { store.isOverridden($0.key) }
        }
        let entries = descriptors.map { describe($0, store: store) }
        return [
            "settings": entries,
            "count": entries.count,
            "overrideCount": store.allOverrides().count,
        ]
    }

    private static func get(_ command: Invocation, store: SettingsStore) throws -> [String: Any] {
        do {
            try store.checkReadable()
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        let key = command.arguments[0]
        guard let descriptor = SettingsRegistry.descriptor(for: key) else {
            throw CLIError.usage("Unknown setting '\(key)'.")
        }
        return describe(descriptor, store: store)
    }

    private static func set(_ command: Invocation, store: SettingsStore) throws -> [String: Any] {
        let key = command.arguments[0]
        let rawValue = command.arguments[1]
        guard let descriptor = SettingsRegistry.descriptor(for: key) else {
            throw CLIError.usage("Unknown setting '\(key)'.")
        }
        let parsed: SettingValue
        do {
            parsed = try descriptor.parseCLIValue(rawValue)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
        let result: (old: SettingValue, new: SettingValue, changed: Bool)
        do {
            result = try store.set(parsed, for: key)
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        var payload: [String: Any] = [
            "key": key,
            "oldValue": result.old.jsonObject,
            "newValue": result.new.jsonObject,
            "default": descriptor.defaultValue.jsonObject,
            "isOverridden": store.isOverridden(key),
            "changed": result.changed,
        ]
        if descriptor.flags.contains(.appliesToNewEdits) {
            payload["appliesTo"] = "new-edits"
        }
        return payload
    }

    private static func reset(_ command: Invocation, store: SettingsStore) throws -> [String: Any] {
        let hasKey = !command.arguments.isEmpty
        let hasSection = command["section"] != nil
        let hasAll = command["all"] != nil
        let modeCount = (hasKey ? 1 : 0) + (hasSection ? 1 : 0) + (hasAll ? 1 : 0)
        guard modeCount == 1 else {
            throw CLIError.usage("Specify exactly one of KEY, --section NAME, or --all.")
        }

        if hasKey {
            let key = command.arguments[0]
            guard SettingsRegistry.descriptor(for: key) != nil else {
                throw CLIError.usage("Unknown setting '\(key)'.")
            }
            let changed: Bool
            do {
                changed = try store.reset(key: key)
            } catch let error as LuttyError {
                throw CLIError.usage(error.localizedDescription)
            }
            let resetKeys = changed ? [key] : []
            return [
                "scope": "key",
                "target": key,
                "resetKeys": resetKeys,
                "resetCount": resetKeys.count,
            ]
        }

        if let rawSection = command["section"] {
            guard let section = SettingsRegistry.section(matchingAlias: rawSection) else {
                let allowed = SettingSection.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown section '\(rawSection)'. Choose one of: \(allowed).")
            }
            let resetKeys: [String]
            do {
                resetKeys = try store.resetSection(section)
            } catch let error as LuttyError {
                throw CLIError.usage(error.localizedDescription)
            }
            return [
                "scope": "section",
                "target": section.rawValue,
                "resetKeys": resetKeys,
                "resetCount": resetKeys.count,
            ]
        }

        let resetKeys: [String]
        do {
            resetKeys = try store.resetAll()
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        return [
            "scope": "all",
            "resetKeys": resetKeys,
            "resetCount": resetKeys.count,
        ]
    }

    private static func exportSettings(_ command: Invocation, store: SettingsStore) throws -> [String: Any] {
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        try Render.requireNewFile(output)
        let data: Data
        do {
            data = try store.exportData()
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        do {
            try data.write(to: output, options: .withoutOverwriting)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw CLIError.failed("E_EXISTS", "Output file already exists: \(output.path)")
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            throw CLIError.failed("E_EXISTS", "Output file already exists: \(output.path)")
        }
        return [
            "output": output.path,
            "version": SettingsStore.currentVersion,
            "overrideCount": store.allOverrides().count,
        ]
    }

    private static func importSettings(_ command: Invocation, store: SettingsStore) throws -> [String: Any] {
        let path = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let plan: SettingsImportPlan
        do {
            plan = try store.importPlan(fromFileAt: path)
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        let dryRun = command["dry-run"] != nil
        if !dryRun {
            do {
                try store.applyImport(plan)
            } catch let error as LuttyError {
                throw CLIError.usage(error.localizedDescription)
            }
        }
        let changes: [[String: Any]] = plan.changes.map { change in
            [
                "key": change.key,
                "oldValue": change.oldValue.jsonObject,
                "newValue": change.newValue.jsonObject,
            ]
        }
        return [
            "path": path.path,
            "version": plan.version,
            "dryRun": dryRun,
            "applied": !dryRun,
            "changes": changes,
            "changeCount": changes.count,
            "unchangedCount": plan.unchangedCount,
            "unknownKeys": plan.unknownKeys,
        ]
    }

    private static func describe(_ descriptor: SettingDescriptor, store: SettingsStore) -> [String: Any] {
        let current = store.value(for: descriptor.key) ?? descriptor.defaultValue
        var result: [String: Any] = [
            "key": descriptor.key,
            "section": descriptor.section.rawValue,
            "title": descriptor.title,
            "summary": descriptor.summary,
            "type": descriptor.kind.typeName,
            "value": current.jsonObject,
            "default": descriptor.defaultValue.jsonObject,
            "isOverridden": store.isOverridden(descriptor.key),
            "flags": descriptor.flags.names,
            "affectsRendering": descriptor.affectsRendering,
        ]
        if descriptor.flags.contains(.appliesToNewEdits) {
            result["appliesTo"] = "new-edits"
        }
        if let note = descriptor.effectiveAppliesToNote {
            result["appliesToNote"] = note
        }
        switch descriptor.kind {
        case .bool, .string, .optionalString:
            break
        case .int(let minVal, let maxVal, let allowed, let unit):
            result["min"] = minVal
            result["max"] = maxVal
            if let allowed { result["allowed"] = allowed }
            if let unit { result["unit"] = unit }
        case .double(let minVal, let maxVal, let step, let unit):
            result["min"] = minVal
            result["max"] = maxVal
            if let step { result["step"] = step }
            if let unit { result["unit"] = unit }
        case .choice(let choices):
            result["choices"] = choices.map { choice -> [String: Any] in
                var entry: [String: Any] = ["value": choice.value, "title": choice.title]
                if let summary = choice.summary { entry["summary"] = summary }
                return entry
            }
            if let prefix = descriptor.openChoicePrefix { result["alsoAccepts"] = "\(prefix)<name>" }
        case .stringList(let allowedValues, let maxItems):
            if let allowedValues { result["allowed"] = allowedValues }
            result["maxItems"] = maxItems
        }
        return result
    }
}
