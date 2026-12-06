import Foundation
import LuttyCore

enum ExportSetCommands {
    static func run(_ command: Invocation, store: ExportSetStore = .shared) throws -> Any {
        switch command.command.id {
        case "export sets list":
            return try list(store: store)
        case "export sets show":
            return try show(command, store: store)
        case "export sets save":
            return try save(command, store: store)
        case "export sets remove":
            return try remove(command, store: store)
        default:
            throw CLIError.usage("Unknown export sets subcommand '\(command.command.id)'.")
        }
    }

    private static func list(store: ExportSetStore) throws -> [String: Any] {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let sets = store.allSets()
        return [
            "sets": sets.map(describe),
            "count": sets.count,
        ]
    }

    private static func show(_ command: Invocation, store: ExportSetStore) throws -> [String: Any] {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let name = command.arguments[0]
        guard let set = store.set(named: name) else {
            throw CLIError.failed("E_EXPORT", "Unknown export set '\(name)'.")
        }
        return describe(set)
    }

    private static func save(_ command: Invocation, store: ExportSetStore) throws -> [String: Any] {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let name = command.arguments[0]
        let presetIDs = command.values("preset")
        guard !presetIDs.isEmpty else {
            throw CLIError.usage("Provide at least one --preset.")
        }
        var resolvedPresets: [Preset] = []
        resolvedPresets.reserveCapacity(presetIDs.count)
        for presetID in presetIDs {
            let resolved = try Preset.named(presetID)
            guard ExportSet.isSupportedPresetID(resolved.id) else {
                throw CLIError.usage("Preset '\(resolved.id)' is not supported in export sets.")
            }
            resolvedPresets.append(resolved)
        }
        let aspect = try command.choice(command["aspect"] ?? "set", from: ["keep", "set"], label: "aspect")
        let location: Bool?
        if let rawLocation = command["location"] {
            location = try command.choice(rawLocation, from: ["include", "omit"], label: "location") == "include"
        } else {
            location = nil
        }
        let settings: [String: String]
        if let rawSettings = command["settings"] {
            settings = try parseScalarSettings(rawSettings)
        } else {
            settings = [:]
        }
        for resolved in resolvedPresets {
            do {
                let kind: ExportMediaKind? = resolved.isUserPreset
                    ? resolved.mediaKinds.first.flatMap(ExportMediaKind.init(rawValue:))
                    : nil
                try ProductionExport.validateSettings(settings, forPreset: resolved.id, mediaKind: kind)
            } catch let error as LuttyError {
                throw CLIError.usage("\(resolved.id): \(error.localizedDescription)")
            }
        }

        let members = resolvedPresets.map { resolved in
            ExportSetMember(preset: resolved.id, aspect: aspect, location: location, settings: settings)
        }
        let saved: ExportSet
        do {
            saved = try store.save(ExportSet(name: name, members: members))
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        return describe(saved)
    }

    static func parseScalarSettings(_ rawJSON: String) throws -> [String: String] {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(rawJSON.utf8))) as? [String: Any] else {
            throw CLIError.usage("--settings takes a JSON object.")
        }
        var parsed: [String: String] = [:]
        parsed.reserveCapacity(object.count)
        for (key, value) in object {
            if let string = value as? String {
                parsed[key] = string
            } else if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    parsed[key] = number.boolValue ? "true" : "false"
                } else {
                    parsed[key] = number.stringValue
                }
            } else {
                throw CLIError.usage("--settings value for '\(key)' must be a string, number, or boolean.")
            }
        }
        return parsed
    }

    private static func remove(_ command: Invocation, store: ExportSetStore) throws -> [String: Any] {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let name = command.arguments[0]
        if let existing = store.set(named: name), existing.isBuiltIn {
            throw CLIError.usage("'\(existing.name)' is a built-in export set and cannot be removed.")
        }
        let removed: ExportSet?
        do {
            removed = try store.remove(named: name)
        } catch let error as LuttyError {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        guard let removed else {
            throw CLIError.failed("E_EXPORT", "Unknown export set '\(name)'.")
        }
        return [
            "removed": describe(removed),
        ]
    }

    static func describe(_ set: ExportSet) -> [String: Any] {
        [
            "id": set.id.uuidString,
            "name": set.name,
            "isBuiltIn": set.isBuiltIn,
            "members": set.members.map { member -> [String: Any] in
                var entry: [String: Any] = [
                    "id": member.id.uuidString,
                    "preset": member.preset,
                    "aspect": member.aspect,
                    "settings": QuickExportValidation.jsonSettings(from: member.settings),
                ]
                if let location = member.location {
                    entry["location"] = location ? "include" : "omit"
                }
                if let stillSettings = member.stillSettings {
                    entry["stillSettings"] = QuickExportValidation.jsonSettings(from: stillSettings)
                }
                if let videoSettings = member.videoSettings {
                    entry["videoSettings"] = QuickExportValidation.jsonSettings(from: videoSettings)
                }
                return entry
            },
        ]
    }
}
