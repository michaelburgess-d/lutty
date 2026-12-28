import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Implements `draft create`, `draft list`, `draft update`, `draft keep`, `draft discard`, and `draft undo`.
enum DraftCommands {
    static let commands: [Command] = [
        .init(
            "draft create NAME --asked TEXT [--kind edit|reel|composite|stream] [--decided TEXT] [--ready true|false] [--folder DIR] [--media PATH]... [--media-mode referenced|managed]",
            1...1, values: ["kind", "asked", "decided", "ready", "folder", "media", "media-mode"],
            repeatable: ["media"], nameWords: 2
        ),
        .init("draft shoot NAME --asked TEXT --decided TEXT --pick PATH... [--alternative PATH]... [--source PICK_NUMBER=PATH]... [--recipe PICK_NUMBER=JSON]... [--warmth VALUE]",
              1...1, values: ["asked", "decided", "pick", "alternative", "source", "recipe", "warmth"],
              repeatable: ["pick", "alternative", "source", "recipe"], nameWords: 2),
        .init("draft replay DRAFT [--recover-missing DIR] [--name NAME] [--replace PATH --with PATH] [--warmth VALUE] [--decided TEXT]",
              1...1, values: ["recover-missing", "name", "replace", "with", "warmth", "decided"], nameWords: 2),
        .init("draft list", 0...0, nameWords: 2),
        .init("draft update DRAFT [--asked TEXT] [--decided TEXT] [--ready true|false]",
              1...1, values: ["asked", "decided", "ready"], nameWords: 2),
        .init("draft keep DRAFT", 1...1, nameWords: 2),
        .init("draft discard DRAFT [--confirm]", 1...1, flags: ["confirm"], nameWords: 2),
        .init("draft undo [PATH]", 0...1, nameWords: 2),
    ]

    static func run(_ command: Invocation) async throws -> Any {
        do {
            switch command.command.id {
            case "draft create": return try await create(command)
            case "draft shoot", "draft replay": return try await ShootDraft.run(command)
            case "draft list": return try await list()
            case "draft update": return try await update(command)
            case "draft keep": return try await keep(command)
            case "draft discard": return try await discard(command)
            case "draft undo": return try await undo(command)
            default: throw CLIError.usage("Unknown draft command: \(command.command.id).")
            }
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
    }

    private static func create(_ command: Invocation) async throws -> [String: Any] {
        let name = command.arguments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CLIError.usage("Draft name must not be empty.") }
        let kind = try command["kind"].map(ProjectCommands.parseKind) ?? .mediaEdit
        guard let asked = command["asked"]?.trimmingCharacters(in: .whitespacesAndNewlines), !asked.isEmpty else {
            throw CLIError.usage("Provide --asked TEXT describing what was requested.")
        }
        let decided = command["decided"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ready = try command["ready"].map { try parseCLIBool($0, option: "ready", command: command) } ?? false
        let mediaMode: MediaStorageMode
        if let raw = command["media-mode"] {
            mediaMode = try command.choice(raw.lowercased(), from: ["referenced", "managed"], label: "media-mode") == "managed" ? .managed : .referenced
        } else {
            mediaMode = .referenced
        }

        let draftsDir = ProjectDraftStore.draftsDirectory()
        try ProjectDraftStore.validateDraftsDirectory(draftsDir)
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: draftsDir)
        let packageURL = ProjectDraftStore.uniquePackageURL(stem: name, in: draftsDir).url
        let metadata = ProjectDraftMetadata(asked: asked, decided: decided, ready: ready)
        let opened = try await ProjectCommands.createPackage(
            at: packageURL, name: name, kind: kind, folder: command["folder"],
            includeSubfolders: false, extraMedia: command.values("media"), mediaMode: mediaMode
        ) { try ProjectDraftStore.writeMetadata(metadata, in: $0.packageURL) }
        return [
            "path": opened.packageURL.path, "name": opened.manifest.name, "kind": opened.manifest.kind.cliName,
            "asked": metadata.asked, "decided": metadata.decided, "ready": metadata.ready,
        ]
    }

    private static func list() async throws -> [String: Any] {
        let draftsDir = ProjectDraftStore.draftsDirectory()
        try ProjectDraftStore.validateDraftsDirectory(draftsDir)
        let drafts = await ProjectDraftStore.list(in: draftsDir).map { item -> [String: Any] in
            [
                "name": item.name, "kind": item.kind?.cliName ?? NSNull(), "path": item.packageURL.path,
                "asked": item.asked, "decided": item.decided, "ready": item.ready, "busy": item.isBusy,
                "modifiedAt": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(item.modifiedAt),
                "picture": item.pictureURL?.path ?? NSNull(), "problem": item.problem ?? NSNull(),
            ]
        }
        return ["draftsDirectory": draftsDir.path, "drafts": drafts]
    }

    private static func update(_ command: Invocation) async throws -> [String: Any] {
        let asked = command["asked"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decided = command["decided"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ready = try command["ready"].map { try parseCLIBool($0, option: "ready", command: command) }
        guard asked != nil || decided != nil || ready != nil else {
            throw CLIError.usage("Provide at least one of --asked, --decided, or --ready.")
        }
        if let asked, asked.isEmpty { throw CLIError.usage("--asked must not be empty.") }
        let draftsDir = ProjectDraftStore.draftsDirectory()
        let url = try ProjectDraftStore.resolveDraftURL(command.arguments[0], draftsDirectory: draftsDir)
        let updated = try await ProjectDraftStore.update(at: url, draftsDirectory: draftsDir, asked: asked, decided: decided, ready: ready)
        return ["name": updated.name, "path": updated.packageURL.path, "asked": updated.asked, "decided": updated.decided, "ready": updated.ready]
    }

    private static func keep(_ command: Invocation) async throws -> [String: Any] {
        let draftsDir = ProjectDraftStore.draftsDirectory()
        let url = try ProjectDraftStore.resolveDraftURL(command.arguments[0], draftsDirectory: draftsDir)
        let kept = try await ProjectDraftStore.keep(at: url, draftsDirectory: draftsDir, projectsDirectory: ProjectDraftStore.defaultProjectsDirectory())
        var result: [String: Any] = [
            "action": "keep", "name": kept.name, "fromPath": kept.fromURL.path,
            "path": kept.destinationURL.path, "renamedForCollision": kept.renamedForCollision,
        ]
        recordUndo(.kept(kept), into: &result)
        return result
    }

    private static func discard(_ command: Invocation) async throws -> [String: Any] {
        let draftsDir = ProjectDraftStore.draftsDirectory()
        let trashOp = try cliTrashOperation()
        let url = try ProjectDraftStore.resolveDraftURL(command.arguments[0], draftsDirectory: draftsDir)
        let discarded = try await ProjectDraftStore.discard(
            at: url, draftsDirectory: draftsDir,
            allowContainedMedia: command["confirm"] != nil,
            confirmHint: "Pass --confirm to move it to the Trash.",
            moveToTrash: trashOp
        )
        var result: [String: Any] = [
            "action": "discard", "name": discarded.name, "fromPath": discarded.fromURL.path,
            "trashPath": discarded.trashURL.path, "containedMediaPaths": discarded.containedMediaPaths,
        ]
        recordUndo(.discarded(discarded), into: &result)
        return result
    }

    private static func undo(_ command: Invocation) async throws -> [String: Any] {
        let draftsDir = ProjectDraftStore.draftsDirectory()
        try ProjectDraftStore.validateDraftsDirectory(draftsDir)
        let entries = try DraftUndoStore.read()
        let entry: DraftUndoEntry
        if let rawTarget = command.arguments.first {
            let key = LibraryPathKey.normalizedFolderPath(WorkspaceState.path(rawTarget))
            guard let matched = entries.first(where: { $0.key == key }) else {
                throw CLIError.failed("E_PROJECT", "No recent keep or discard record was found for ‘\(rawTarget)’.")
            }
            entry = matched
        } else if let latest = entries.first {
            if FileStatIdentity.stat(at: latest.targetURL) == nil {
                try? DraftUndoStore.mutate { $0.removeAll { $0.key == latest.key } }
                throw CLIError.failed("E_PROJECT", "‘\(latest.targetURL.lastPathComponent)’ is no longer at ‘\(latest.targetURL.path)’. Removed that undo entry.")
            }
            entry = latest
        } else {
            throw CLIError.failed("E_PROJECT", "There is no recent keep or discard to undo.")
        }

        switch entry {
        case .kept(let record):
            let restored = try await ProjectDraftStore.undoKeep(record, draftsDirectory: draftsDir)
            try? DraftUndoStore.mutate { $0.removeAll { $0.key == entry.key } }
            return ["action": "keep", "undone": true, "name": record.name, "fromPath": record.destinationURL.path, "path": restored.path]
        case .discarded(let record):
            let restored = try await ProjectDraftStore.undoDiscard(record, draftsDirectory: draftsDir)
            try? DraftUndoStore.mutate { $0.removeAll { $0.key == entry.key } }
            return ["action": "discard", "undone": true, "name": record.name, "fromPath": record.trashURL.path, "path": restored.path]
        }
    }

    private static func recordUndo(_ entry: DraftUndoEntry, into result: inout [String: Any]) {
        do {
            try DraftUndoStore.mutate {
                $0.removeAll { $0.key == entry.key }
                $0.insert(entry, at: 0)
            }
            result["undoCommand"] = ["draft", "undo", entry.targetURL.path]
        } catch {
            result["warning"] = "Could not save undo record: \(error.localizedDescription)"
        }
    }

    /// CLI-only Trash override honouring an absolute `LUTTY_TRASH_DIR` path so tests never touch the real Trash.
    private static func cliTrashOperation() throws -> ScratchProjectManager.TrashOperation {
        guard let raw = ProcessInfo.processInfo.environment["LUTTY_TRASH_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return ScratchProjectManager.systemTrash }
        guard raw.hasPrefix("/") else {
            throw CLIError.failed("E_PROJECT", "LUTTY_TRASH_DIR must be an absolute path.")
        }
        let trashRoot = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        return { url in
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: trashRoot)
            let target = ProjectDraftStore.uniquePackageURL(stem: url.deletingPathExtension().lastPathComponent, in: trashRoot).url
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }
}

private enum DraftUndoEntry: Codable {
    case kept(KeptDraft), discarded(DiscardedDraft)
    var targetURL: URL {
        switch self {
        case .kept(let r): r.destinationURL
        case .discarded(let r): r.trashURL
        }
    }
    var key: String { LibraryPathKey.normalizedFolderPath(targetURL.path) }
}

private enum DraftUndoStore {
    private static var fileURL: URL { RecentProjectsStore.stateDirectory().appending(path: "draft-undo.json").standardizedFileURL }
    private static var lockURL: URL { fileURL.deletingLastPathComponent().appending(path: ".draft-undo.json.lock") }

    static func read() throws -> [DraftUndoEntry] {
        do {
            guard let data = try ProjectPackageStore.readRegularFileNoFollowIfPresent(
                at: fileURL, fileName: fileURL.lastPathComponent, maxBytes: 1024 * 1024
            ) else { return [] }
            return try JSONDecoder().decode([DraftUndoEntry].self, from: data)
        } catch {
            throw CLIError.failed("E_PROJECT", "Could not read draft undo ledger: \(error.localizedDescription)")
        }
    }

    static func mutate(_ body: (inout [DraftUndoEntry]) -> Void) throws {
        let dir = fileURL.deletingLastPathComponent()
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: dir)
        try POSIXFileLock.withExclusiveLock(at: lockURL, timeout: .seconds(5)) {
            var entries = try read()
            body(&entries)
            if entries.count > 32 { entries = Array(entries.prefix(32)) }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var data = try encoder.encode(entries); data.append(0x0A)
            try ProjectPackageStore.writePrivateAtomicData(data, to: fileURL, in: dir)
        }
    }
}
