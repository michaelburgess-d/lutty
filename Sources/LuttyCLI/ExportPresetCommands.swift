import Foundation
import LuttyCore

enum ExportPresetCommands {
    static func list(_ command: Invocation, store: UserExportPresetStore = .shared) throws -> Any {
        let kind: String?
        if let rawKind = command["kind"] {
            kind = try command.choice(rawKind, from: ["photo", "video", "all"], label: "kind")
        } else {
            kind = nil
        }
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        return try json(Preset.list(kind: kind, store: store))
    }

    static func show(_ command: Invocation, store: UserExportPresetStore = .shared) throws -> Any {
        try json(Preset.named(command.arguments[0], store: store))
    }

    static func run(_ command: Invocation, store: UserExportPresetStore = .shared) throws -> Any {
        switch command.command.id {
        case "export presets save":
            return try save(command, store: store)
        case "export presets rename":
            return try rename(command, store: store)
        case "export presets remove":
            return try remove(command, store: store)
        default:
            throw CLIError.usage("Unknown export presets subcommand '\(command.command.id)'.")
        }
    }

    private static func save(_ command: Invocation, store: UserExportPresetStore) throws -> Any {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let name = command.arguments[0]
        guard let rawKind = command["kind"] else {
            throw CLIError.usage("Provide --kind photo or --kind video.")
        }
        let kindChoice = try command.choice(rawKind, from: ["photo", "video"], label: "kind")
        let mediaKind: ExportMediaKind = kindChoice == "photo" ? .photo : .video

        let defaultBase = mediaKind == .photo ? "custom-photo" : "custom-video"
        let rawBase = command["base-preset"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? defaultBase
        guard rawBase != "prototype" else {
            throw CLIError.usage("Preset 'prototype' cannot be used as a saved preset base.")
        }
        guard !rawBase.hasPrefix(UserExportPreset.idPrefix) else {
            throw CLIError.usage("Saved export presets cannot chain to another user preset.")
        }
        let basePresetID = ExportPresetCatalog.canonicalID(for: rawBase, isVideo: mediaKind == .video)
        guard let baseDefinition = ExportPresetCatalog.definition(for: basePresetID) else {
            throw CLIError.usage("Unknown base export preset '\(rawBase)'.")
        }
        guard baseDefinition.supportedKinds.contains(mediaKind) else {
            throw CLIError.usage("Base preset '\(basePresetID)' does not support \(mediaKind.title.lowercased()) exports.")
        }

        let defaultAspect = (baseDefinition.dimensions.width != nil && baseDefinition.dimensions.height != nil)
            ? "set" : "keep"
        let aspect = try command.choice(command["aspect"] ?? defaultAspect, from: ["keep", "set"], label: "aspect")

        let explicitLocation = try command["location"].map {
            try command.choice($0, from: ["include", "omit"], label: "location")
        }
        let stripGPS = command["strip-gps"] != nil
        if stripGPS && explicitLocation == "include" {
            throw CLIError.usage("--strip-gps cannot be combined with --location include.")
        }
        let includeLocation: Bool
        if stripGPS {
            includeLocation = false
        } else if let explicitLocation {
            includeLocation = explicitLocation == "include"
        } else {
            includeLocation = ExportSetMember.defaultLocation(forPreset: baseDefinition.id)
        }

        let includeMetadata = try command.choice(command["metadata"] ?? "include", from: ["include", "omit"], label: "metadata") == "include"

        var settings: [String: String]
        if let rawSettings = command["settings"] {
            settings = try ExportSetCommands.parseScalarSettings(rawSettings)
        } else {
            settings = [:]
        }
        if settings.keys.contains("stripGPS") || settings.keys.contains("includeMetadata") {
            throw CLIError.usage("Use --strip-gps, --location, and --metadata instead of setting stripGPS or includeMetadata inside --settings.")
        }
        if let rawDPI = command["dpi"] {
            let dpi = try command.integer(rawDPI, in: 1...2400, label: "dpi")
            settings["dpi"] = String(dpi)
        }

        let candidate = UserExportPreset(
            name: name,
            mediaKind: mediaKind,
            basePreset: basePresetID,
            aspect: aspect,
            includeLocation: includeLocation,
            includeMetadata: includeMetadata,
            settings: settings
        )
        let saved: UserExportPreset
        do {
            saved = try store.save(candidate)
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        return try json(Preset(userPreset: saved))
    }

    private static func rename(_ command: Invocation, store: UserExportPresetStore) throws -> Any {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let targetQuery = command.arguments[0]
        let newName = command.arguments[1]
        guard let target = store.preset(idOrName: targetQuery) else {
            throw CLIError.failed("E_EXPORT", "Unknown export preset '\(targetQuery)'.")
        }
        let updated: UserExportPreset
        do {
            updated = try store.rename(id: target.id, to: newName)
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        return try json(Preset(userPreset: updated))
    }

    private static func remove(_ command: Invocation, store: UserExportPresetStore) throws -> Any {
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        let targetQuery = command.arguments[0]
        guard let target = store.preset(idOrName: targetQuery) else {
            throw CLIError.failed("E_EXPORT", "Unknown export preset '\(targetQuery)'.")
        }
        let removed: UserExportPreset?
        do {
            removed = try store.remove(id: target.id)
        } catch let error as LuttyError {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        guard let removed else {
            throw CLIError.failed("E_EXPORT", "Unknown export preset '\(targetQuery)'.")
        }
        return [
            "removed": try json(Preset(userPreset: removed)),
        ]
    }
}
