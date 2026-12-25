import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyUnify

/// Implements `draft create`, `draft list`, `draft update`, `draft keep`, and `draft discard`.
enum DraftCommands {
    static let commands: [Command] = [
        .init(
            "draft create NAME --kind edit|reel|composite|stream --asked TEXT [--decided TEXT] [--ready true|false] [--folder DIR] [--include-subfolders] [--media PATH]... [--media-mode referenced|managed]",
            1...1, values: ["kind", "asked", "decided", "ready", "folder", "media", "media-mode"],
            flags: ["include-subfolders"], repeatable: ["media"], nameWords: 2
        ),
        .init("draft list", 0...0, nameWords: 2),
        .init("draft update DRAFT [--asked TEXT] [--decided TEXT] [--ready true|false]",
              1...1, values: ["asked", "decided", "ready"], nameWords: 2),
        .init("draft keep TARGET [--undo]", 1...1, flags: ["undo"], nameWords: 2),
        .init("draft discard TARGET [--undo]", 1...1, flags: ["undo"], nameWords: 2),
    ]

    static func run(_ command: Invocation) async throws -> Any {
        switch command.command.id {
        case "draft create": return try await create(command)
        case "draft list": return await list()
        case "draft update": return try await update(command)
        case "draft keep": return try await keep(command)
        case "draft discard": return try await discard(command)
        default: throw CLIError.usage("Unknown draft command: \(command.command.id).")
        }
    }

    // MARK: - draft create

    private static func create(_ command: Invocation) async throws -> [String: Any] {
        let name = command.arguments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CLIError.usage("Draft name must not be empty.") }
        guard let rawKind = command["kind"] else { throw CLIError.usage("Provide --kind edit|reel|composite|stream.") }
        let kind = try ProjectCommands.parseKind(rawKind)
        guard let asked = command["asked"]?.trimmingCharacters(in: .whitespacesAndNewlines), !asked.isEmpty else {
            throw CLIError.usage("Provide --asked TEXT describing what was requested.")
        }
        let decided = command["decided"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ready = try command["ready"].map { try parseCLIBool($0, option: "ready", command: command) } ?? false
        let mediaMode: MediaStorageMode = if let rawMode = command["media-mode"] {
            try command.choice(rawMode.lowercased(), from: ["referenced", "managed"], label: "media-mode") == "managed" ? .managed : .referenced
        } else { .referenced }

        let draftsDir = ProjectFolders.draftsDirectory()
        do { try ProjectPackageStore.ensureNonSymlinkDirectory(at: draftsDir) }
        catch { throw ProjectWorkspaceBridge.mapProjectError(error) }
        let packageURL = ProjectFolders.uniquePackageURL(stem: name, in: draftsDir).url

        var linkedFolder: ProjectFolderRef?
        var collectedURLs: [URL] = []
        var seenPaths: Set<String> = []
        func appendMedia(_ url: URL) {
            let normalized = LibraryPathKey.normalizedFilePath(url.path)
            if seenPaths.insert(normalized).inserted { collectedURLs.append(URL(fileURLWithPath: normalized)) }
        }

        let includeSubfolders = command["include-subfolders"] != nil
        if let rawFolder = command["folder"] {
            let folderURL = URL(fileURLWithPath: WorkspaceState.path(rawFolder), isDirectory: true)
            try ProjectCommands.requireDirectory(folderURL, label: "folder")
            linkedFolder = ProjectPathResolver.makeFolderRef(for: folderURL, packageURL: packageURL, includeSubfolders: includeSubfolders)
            try MediaFiles.scan(folderURL, recursive: includeSubfolders).forEach(appendMedia)
        } else if includeSubfolders {
            throw CLIError.usage("--include-subfolders requires --folder.")
        }

        var explicitPaths: Set<String> = []
        for rawMedia in command.values("media") {
            let url = URL(fileURLWithPath: WorkspaceState.path(rawMedia))
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                throw CLIError.failed("E_MEDIA", "Media file does not exist: \(url.path).")
            }
            let items: [URL] = isDir.boolValue ? try MediaFiles.scan(url, recursive: false) : [url]
            for item in items {
                guard MediaFiles.isMedia(item) else { throw CLIError.failed("E_MEDIA", "Unsupported media item \(item.lastPathComponent).") }
                explicitPaths.insert(LibraryPathKey.normalizedFilePath(item.path))
                appendMedia(item)
            }
        }

        var mediaItems = ProjectPathResolver.makeMediaRefs(for: collectedURLs, packageURL: packageURL)
        for index in mediaItems.indices where explicitPaths.contains(LibraryPathKey.normalizedFilePath(mediaItems[index].absolutePath)) {
            mediaItems[index].addedIndividually = true
        }

        let now = Date()
        var manifest = ProjectManifest(
            name: name, kind: kind, createdAt: now, modifiedAt: now,
            mediaStorageMode: (mediaMode == .managed && !mediaItems.isEmpty) ? .referenced : mediaMode,
            linkedFolder: linkedFolder, mediaItems: mediaItems
        )
        manifest.viewState.selectedMediaID = mediaItems.first?.id

        var unifyState: ProjectUnifyState?
        if kind == .reel {
            var scanned = WorkspaceState()
            scanned.files = collectedURLs.map(\.path)
            await scanned.readNewCameraFacts()
            unifyState = await ProjectCommands.newReelState(scanned.pictures.map { UnifySource(url: WorkspaceState.url($0)) })
        }

        let metadata = ProjectDraftMetadata(asked: asked, decided: decided, ready: ready, updatedAt: now)
        let opened: OpenedProjectPackage
        do {
            let created = try await ProjectPackageStore.create(
                at: packageURL, manifest: manifest, exportConfiguration: ProjectExportConfiguration.newProject(kind),
                unifyState: unifyState,
                compositeProject: kind == .composite ? CompositeProject(name: name) : nil,
                recordState: (kind == .composite || kind == .stream) ? ProjectRecordState() : nil,
                batchState: kind == .mediaEdit ? ProjectBatchState() : nil,
                overwrite: false, keepsReplaced: true
            )
            opened = try await ProjectPackageStore.complete(created) { opened in
                try await ProjectWorkspaceBridge.readNewCameraFacts(of: collectedURLs, in: opened.libraryStore)
                if mediaMode == .managed && !mediaItems.isEmpty {
                    let consolidated = try await ProjectPackageStore.consolidateMedia(
                        in: opened.packageURL, libraryStore: opened.libraryStore, dryRun: false
                    )
                    opened.manifest = consolidated.updatedManifest
                    opened.resolvedMedia = ProjectPathResolver.resolve(mediaRefs: consolidated.updatedManifest.mediaItems, packageURL: opened.packageURL)
                }
                try ProjectDraftStore.writeMetadata(metadata, in: opened.packageURL)
            }
            await opened.libraryStore.checkpointAndClose()
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }

        return [
            "path": opened.packageURL.path, "id": opened.manifest.id.uuidString, "name": opened.manifest.name,
            "kind": opened.manifest.kind.rawValue, "cliKind": opened.manifest.kind.cliName,
            "asked": metadata.asked, "decided": metadata.decided, "ready": metadata.ready,
            "modifiedAt": iso8601(opened.manifest.modifiedAt),
            "mediaStorageMode": opened.manifest.mediaStorageMode.rawValue,
            "linkedFolder": opened.resolvedLinkedFolder?.path ?? opened.manifest.linkedFolder?.absolutePath ?? NSNull(),
            "mediaCount": opened.manifest.mediaItems.count,
            "deliverable": opened.manifest.kind.deliverableSummary, "draftsDirectory": draftsDir.path,
        ]
    }

    // MARK: - draft list / update

    private static func list() async -> [String: Any] {
        let draftsDir = ProjectFolders.draftsDirectory()
        let summaries = await ProjectDraftStore.list(in: draftsDir)
        let rows: [[String: Any]] = summaries.map { item in
            [
                "id": item.projectID?.uuidString ?? NSNull(), "name": item.name,
                "kind": item.kind?.rawValue ?? NSNull(), "cliKind": item.kind?.cliName ?? NSNull(),
                "path": item.packageURL.path, "asked": item.asked, "decided": item.decided,
                "ready": item.ready, "modifiedAt": iso8601(item.modifiedAt), "mediaCount": item.mediaCount,
                "picture": item.pictureURL?.path ?? NSNull(), "pictureNote": item.pictureNote ?? NSNull(),
                "problem": item.problem ?? NSNull(),
            ]
        }
        return [
            "draftsDirectory": draftsDir.path, "count": summaries.count,
            "readyCount": summaries.count(where: { $0.ready && !$0.isDamaged }),
            "damagedCount": summaries.count(where: \.isDamaged), "drafts": rows,
        ]
    }

    private static func update(_ command: Invocation) async throws -> [String: Any] {
        let asked = command["asked"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decided = command["decided"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ready = try command["ready"].map { try parseCLIBool($0, option: "ready", command: command) }
        guard asked != nil || decided != nil || ready != nil else {
            throw CLIError.usage("Provide at least one of --asked, --decided, or --ready.")
        }
        if let asked, asked.isEmpty { throw CLIError.usage("--asked must not be empty.") }
        let draftsDir = ProjectFolders.draftsDirectory()
        do {
            let packageURL = try ProjectDraftStore.resolveDraftURL(command.arguments[0], draftsDirectory: draftsDir)
            let updated = try await ProjectDraftStore.update(at: packageURL, draftsDirectory: draftsDir, asked: asked, decided: decided, ready: ready)
            return [
                "id": updated.projectID?.uuidString ?? NSNull(), "name": updated.name,
                "kind": updated.kind?.rawValue ?? NSNull(), "cliKind": updated.kind?.cliName ?? NSNull(),
                "path": updated.packageURL.path, "asked": updated.asked, "decided": updated.decided,
                "ready": updated.ready, "modifiedAt": iso8601(updated.modifiedAt), "mediaCount": updated.mediaCount,
            ]
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
    }

    // MARK: - draft keep / discard

    private static func keep(_ command: Invocation) async throws -> [String: Any] {
        let draftsDir = ProjectFolders.draftsDirectory()
        if command["undo"] != nil {
            let key = LibraryPathKey.normalizedFolderPath(WorkspaceState.path(command.arguments[0]))
            guard let record = try DraftUndoStore.read().kept.first(where: { LibraryPathKey.normalizedFolderPath($0.destinationURL.path) == key }) else {
                throw CLIError.failed("E_PROJECT", "No recent keep record was found for ‘\(command.arguments[0])’.")
            }
            let restoredURL: URL
            do { restoredURL = try await ProjectDraftStore.undoKeep(record, draftsDirectory: draftsDir) }
            catch { throw ProjectWorkspaceBridge.mapProjectError(error) }
            try? DraftUndoStore.mutate { $0.kept.removeAll { LibraryPathKey.normalizedFolderPath($0.destinationURL.path) == key } }
            return [
                "action": "keep", "undone": true, "id": record.projectID.uuidString, "name": record.name,
                "kind": record.kind.rawValue, "cliKind": record.kind.cliName,
                "fromPath": record.destinationURL.path, "path": restoredURL.path,
                "asked": record.draft.asked, "decided": record.draft.decided, "ready": record.draft.ready,
            ]
        }
        do {
            let packageURL = try ProjectDraftStore.resolveDraftURL(command.arguments[0], draftsDirectory: draftsDir)
            let kept = try await ProjectDraftStore.keep(at: packageURL, draftsDirectory: draftsDir, projectsDirectory: ProjectFolders.defaultProjectsDirectory())
            let key = LibraryPathKey.normalizedFolderPath(kept.destinationURL.path)
            try? DraftUndoStore.mutate { ledger in
                ledger.kept.removeAll { LibraryPathKey.normalizedFolderPath($0.destinationURL.path) == key }
                ledger.kept.insert(kept, at: 0)
                if ledger.kept.count > 32 { ledger.kept = Array(ledger.kept.prefix(32)) }
            }
            return [
                "action": "keep", "undone": false, "id": kept.projectID.uuidString, "name": kept.name,
                "kind": kept.kind.rawValue, "cliKind": kept.kind.cliName,
                "fromPath": kept.fromURL.path, "path": kept.destinationURL.path,
                "renamedForCollision": kept.renamedForCollision, "recentAdded": kept.recentAdded,
                "undoCommand": ["draft", "keep", "--undo", kept.destinationURL.path],
            ]
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
    }

    private static func discard(_ command: Invocation) async throws -> [String: Any] {
        let draftsDir = ProjectFolders.draftsDirectory()
        if command["undo"] != nil {
            let key = LibraryPathKey.normalizedFolderPath(WorkspaceState.path(command.arguments[0]))
            let trashURL = URL(fileURLWithPath: key, isDirectory: true).standardizedFileURL
            let record = (try? DraftUndoStore.read().discarded.first { LibraryPathKey.normalizedFolderPath($0.trashURL.path) == key })
                ?? DiscardedDraft(name: trashURL.deletingPathExtension().lastPathComponent,
                                  fromURL: draftsDir.appending(path: trashURL.lastPathComponent, directoryHint: .isDirectory),
                                  trashURL: trashURL)
            let restoredURL: URL
            do { restoredURL = try await ProjectDraftStore.undoDiscard(record, draftsDirectory: draftsDir) }
            catch { throw ProjectWorkspaceBridge.mapProjectError(error) }
            try? DraftUndoStore.mutate { $0.discarded.removeAll { LibraryPathKey.normalizedFolderPath($0.trashURL.path) == key } }
            return ["action": "discard", "undone": true, "name": record.name, "fromPath": record.trashURL.path, "path": restoredURL.path]
        }
        do {
            let packageURL = try ProjectDraftStore.resolveDraftURL(command.arguments[0], draftsDirectory: draftsDir)
            let discarded = try await ProjectDraftStore.discard(at: packageURL, draftsDirectory: draftsDir)
            let key = LibraryPathKey.normalizedFolderPath(discarded.trashURL.path)
            try? DraftUndoStore.mutate { ledger in
                ledger.discarded.removeAll { LibraryPathKey.normalizedFolderPath($0.trashURL.path) == key }
                ledger.discarded.insert(discarded, at: 0)
                if ledger.discarded.count > 32 { ledger.discarded = Array(ledger.discarded.prefix(32)) }
            }
            let n = discarded.containedMediaPaths.count
            let warning: String? = n == 0 ? nil : "This draft held \(n) media \(n == 1 ? "file" : "files") inside its package. Moving it to the Trash moved \(n == 1 ? "that copy" : "those copies") too. Undo or restore from the Trash to get \(n == 1 ? "that copy" : "those copies") back."
            return [
                "action": "discard", "undone": false, "name": discarded.name,
                "fromPath": discarded.fromURL.path, "trashPath": discarded.trashURL.path,
                "containedMediaCount": n, "containedMediaPaths": discarded.containedMediaPaths,
                "warning": warning ?? NSNull(),
                "undoCommand": ["draft", "discard", "--undo", discarded.trashURL.path],
            ]
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
    }

    private static func iso8601(_ date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }
}

/// Persists recent CLI keep/discard records in `LUTTY_STATE_DIR` so one `--undo` command can put a draft back.
private enum DraftUndoStore {
    struct Ledger: Codable { var kept: [KeptDraft] = []; var discarded: [DiscardedDraft] = [] }
    private static var fileURL: URL { ProjectFolders.stateDirectory().appending(path: "draft-undo.json").standardizedFileURL }
    private static var lockURL: URL { fileURL.deletingLastPathComponent().appending(path: ".draft-undo.json.lock") }

    static func read() throws -> Ledger {
        guard let data = try ProjectPackageStore.readRegularFileNoFollowIfPresent(
            at: fileURL, fileName: fileURL.lastPathComponent, maxBytes: 1024 * 1024
        ) else { return Ledger() }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Ledger.self, from: data)) ?? Ledger()
    }

    static func mutate(_ body: (inout Ledger) -> Void) throws {
        let dir = fileURL.deletingLastPathComponent()
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: dir)
        try POSIXFileLock.withExclusiveLock(at: lockURL, timeout: .seconds(5)) {
            var ledger = try read()
            body(&ledger)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            var data = try encoder.encode(ledger)
            data.append(0x0A)
            try ProjectPackageStore.writePrivateAtomicData(data, to: fileURL, in: dir)
        }
    }
}
