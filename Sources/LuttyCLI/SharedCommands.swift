import Foundation
import LuttyCore
import LuttyProject

/// Implements the `shared` CLI commands (`shared list`, `shared show`, `shared open`, `shared remove`)
/// and records completed CLI exports and camera deliveries into the shared app-global history store.
enum SharedCommands {
    static func run(_ command: Invocation, project: String?) async throws -> Any {
        switch command.command.id {
        case "shared list":
            return await list()
        case "shared show":
            return try await show(command)
        case "shared open":
            return try await open(command, project: project)
        case "shared remove":
            return try await remove(command)
        default:
            throw CLIError.usage("Unknown shared command: \(command.command.id).")
        }
    }

    // MARK: - Commands

    private static func list() async -> [String: Any] {
        let entries = await SharedHistoryStore.shared.resolvedEntries()
        return [
            "count": entries.count,
            "totalCopyBytes": SharedHistoryStore.totalCopiesBytes(in: entries),
            "items": entries.map(summaryJSON),
        ]
    }

    private static func show(_ command: Invocation) async throws -> [String: Any] {
        let id = try parseID(command.arguments[0])
        let entries = await SharedHistoryStore.shared.resolvedEntries()
        guard let item = entries.first(where: { $0.id == id })?.item else {
            throw CLIError.failed("E_NOT_FOUND", "No shared item matches '\(command.arguments[0])'.")
        }
        let resolved = await SharedHistoryStore.shared.resolveForOpen(item)
        var result = summaryJSON(resolved)
        result["totalCopyBytes"] = SharedHistoryStore.totalCopiesBytes(in: entries)
        result["edit"] = try json(item.edit.withoutBookmark())
        return result
    }

    private static func open(_ command: Invocation, project: String?) async throws -> [String: Any] {
        let id = try parseID(command.arguments[0])
        guard let rawProjectPath = command["project"] ?? project, !rawProjectPath.isEmpty else {
            throw CLIError.usage("Provide --project PATH.")
        }
        guard let item = await SharedHistoryStore.shared.item(id: id) else {
            throw CLIError.failed("E_NOT_FOUND", "No shared item matches '\(command.arguments[0])'.")
        }
        let resolved = await SharedHistoryStore.shared.resolveForOpen(item)
        guard resolved.hasOriginalOnThisMac else {
            throw CLIError.failed("E_MEDIA", "The original for this shared item is not on this Mac.")
        }
        let originalURL: URL
        let restoredFromCopy: Bool
        if let found = resolved.resolvedOriginalURL {
            originalURL = found
            restoredFromCopy = false
        } else if let copyURL = resolved.keptCopyURL {
            do {
                let restored = try SharedOriginalCopies.restoreFromKeptCopy(item: item, copyURL: copyURL)
                originalURL = restored.url
                restoredFromCopy = true
                _ = try? await SharedHistoryStore.shared.updateOriginal(id: item.id, url: restored.url)
            } catch {
                throw CLIError.failed("E_MEDIA", error.localizedDescription)
            }
        } else {
            let reason = resolved.isOriginalUnmountedVolume
                ? "The original file is on a drive or card that is not connected."
                : "The original file could not be found. It may have been moved or deleted."
            throw CLIError.failed("E_MEDIA", reason)
        }

        let packageURL = ProjectWorkspaceBridge.packageURL(for: rawProjectPath)
        let projectName: String = {
            let stem = packageURL.deletingPathExtension().lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stem.isEmpty { return stem }
            return originalURL.deletingPathExtension().lastPathComponent
        }()
        let mediaRefs = ProjectPathResolver.makeMediaRefs(for: [originalURL], packageURL: packageURL)
        let manifest = ProjectManifest(
            name: projectName.isEmpty ? ProjectKind.mediaEdit.untitledName : projectName,
            kind: .mediaEdit,
            mediaStorageMode: .referenced,
            mediaItems: mediaRefs,
            viewState: ProjectViewState(lastPage: "looks", selectedMediaID: mediaRefs.first?.id)
        )

        let externalStylePaths = referencedStylePaths(in: item.edit)
        let editToSave = item.edit.withoutBookmark()

        let opened: OpenedProjectPackage
        do {
            let created = try await ProjectPackageStore.create(
                at: packageURL,
                manifest: manifest,
                exportConfiguration: ProjectExportConfiguration.newProject(.mediaEdit),
                batchState: ProjectBatchState(),
                overwrite: false,
                keepsReplaced: true
            )
            opened = try await ProjectPackageStore.complete(created) { opened in
                _ = try await ProjectWorkspaceBridge.readNewCameraFacts(of: [originalURL], in: opened.libraryStore)
                var batch = LibraryMutationBatch()
                var storedEdit = editToSave
                storedEdit.bookmark = SharedHistoryStore.createBookmark(for: originalURL)
                batch.setEdit(storedEdit, forFilePath: originalURL.path)
                if !externalStylePaths.isEmpty {
                    batch.styles = externalStylePaths
                }
                try await opened.libraryStore.saveMutations(batch)
            }
            await opened.libraryStore.checkpointAndClose()
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }

        return [
            "id": item.id.uuidString,
            "projectPath": opened.packageURL.path,
            "projectID": opened.manifest.id.uuidString,
            "originalPath": originalURL.path,
            "restoredFromCopy": restoredFromCopy,
            "edit": try json(editToSave),
        ]
    }

    private static func remove(_ command: Invocation) async throws -> [String: Any] {
        let removeCopy = command["copy"] != nil
        let removeAllCopies = command["copies"] != nil
        if removeCopy && removeAllCopies {
            throw CLIError.usage("Use either --copy or --copies, not both.")
        }
        if removeAllCopies {
            guard command.arguments.isEmpty else {
                throw CLIError.usage("Use --copies without an ID, or pass an ID with --copy.")
            }
            let cleared: Int
            do {
                cleared = try await SharedHistoryStore.shared.removeAllCopies()
            } catch {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            return [
                "removedCopies": cleared,
                "totalCopyBytes": Int64(0),
            ]
        }
        guard let rawID = command.arguments.first else {
            throw CLIError.usage(command.command.usage)
        }
        let id = try parseID(rawID)
        guard await SharedHistoryStore.shared.item(id: id) != nil else {
            throw CLIError.failed("E_NOT_FOUND", "No shared item matches '\(rawID)'.")
        }
        if removeCopy {
            let removedCopy: Bool
            do {
                removedCopy = try await SharedHistoryStore.shared.removeCopy(id: id)
            } catch {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            let remainingBytes = SharedHistoryStore.totalCopiesBytes(in: await SharedHistoryStore.shared.resolvedEntries())
            return [
                "id": id.uuidString,
                "removed": false,
                "removedCopy": removedCopy,
                "totalCopyBytes": remainingBytes,
            ]
        }
        do {
            _ = try await SharedHistoryStore.shared.remove(id: id)
        } catch {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }
        return [
            "id": id.uuidString,
            "removed": true,
        ]
    }

    // MARK: - Recording Completed CLI Shares

    /// Records a single completed queued export job (`export run`, `export quick`, `export retry`,
    /// `export batch`, `export split`, `export carousel`) into `SharedHistoryStore`. Never throws.
    static func recordCompletedJob(_ job: WorkspaceState.Job, outputs: [URL]) async {
        guard let recipe = job.recipe, !outputs.isEmpty else { return }
        let sourceURL = URL(fileURLWithPath: job.file).standardizedFileURL
        let presetID = recipe.preset
        let presetTitle = (try? Preset.named(presetID))?.title ?? presetID
        let edit = ProjectWorkspaceBridge.libraryEdit(from: recipe.decision, preserving: nil)
        let saved = await SharedHistoryStore.recordShareOffMain(
            store: .shared,
            source: sourceURL,
            outputs: outputs,
            edit: edit,
            destinationID: presetID,
            destinationName: presetTitle,
            projectID: job.projectID,
            projectPath: job.projectPath
        )
        await ensureKeptCopy(for: saved, source: sourceURL, projectPath: job.projectPath)
    }

    /// Records a completed `project export` Photo & Video output into `SharedHistoryStore`. Never throws.
    static func recordProjectExport(
        source: URL,
        outputs: [URL],
        decision: Decision,
        presetID: String,
        projectID: UUID,
        projectPath: String
    ) async {
        guard !outputs.isEmpty else { return }
        let presetTitle = (try? Preset.named(presetID))?.title ?? presetID
        let edit = ProjectWorkspaceBridge.libraryEdit(from: decision, preserving: nil)
        let saved = await SharedHistoryStore.recordShareOffMain(
            store: .shared,
            source: source,
            outputs: outputs,
            edit: edit,
            destinationID: presetID,
            destinationName: presetTitle,
            projectID: projectID,
            projectPath: projectPath
        )
        await ensureKeptCopy(for: saved, source: source, projectPath: projectPath)
    }

    /// Records a completed `camera latest` photo into `SharedHistoryStore`. Never throws or fails the command.
    static func recordCameraLatest(
        source: URL,
        output: URL,
        decision: Decision,
        target: QuickDelivery.Target
    ) async {
        let edit = ProjectWorkspaceBridge.libraryEdit(from: decision, preserving: nil)
        let saved = await SharedHistoryStore.recordShareOffMain(
            store: .shared,
            source: source,
            outputs: [output],
            edit: edit,
            destinationID: target.rawValue,
            destinationName: targetTitle(target),
            projectID: nil,
            projectPath: nil
        )
        await ensureKeptCopy(for: saved, source: source, projectPath: nil)
    }

    /// Runs the detached `--shared-copy-worker` process for cross-volume real copies so the parent CLI
    /// command can return immediately while the copy finishes safely under `Originals/.copy.lock`.
    static func runCopyWorker(entryID: String, sourcePath: String, projectPath: String?) async {
        guard let uuid = UUID(uuidString: entryID) else { return }
        let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
        await Task.detached(priority: .background) {
            _ = await SharedOriginalCopies.keepCopy(
                for: uuid,
                source: sourceURL,
                projectPath: projectPath,
                in: .shared,
                allowRealCopy: true
            )
        }.value
    }

    /// Waits inline for an APFS clone or reuse of an existing copy; if a cross-volume real copy is
    /// needed, launches a detached `--shared-copy-worker` (falling back inline only if spawning fails).
    private static func ensureKeptCopy(for saved: SharedItem?, source: URL, projectPath: String?) async {
        guard let saved else { return }
        let outcome = await SharedOriginalCopies.keepCopy(
            for: saved.id,
            source: source,
            projectPath: projectPath,
            in: .shared,
            allowRealCopy: false
        )
        guard outcome == .needsRealCopy else { return }
        if !spawnDetachedCopyWorker(entryID: saved.id, source: source, projectPath: projectPath) {
            _ = await SharedOriginalCopies.keepCopy(
                for: saved.id,
                source: source,
                projectPath: projectPath,
                in: .shared,
                allowRealCopy: true
            )
        }
    }

    private static func spawnDetachedCopyWorker(entryID: UUID, source: URL, projectPath: String?) -> Bool {
        let worker = Process()
        worker.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        var arguments = ["--shared-copy-worker", entryID.uuidString, source.standardizedFileURL.path]
        if let projectPath, !projectPath.isEmpty {
            arguments.append(projectPath)
        }
        worker.arguments = arguments
        worker.standardInput = FileHandle.nullDevice
        worker.standardOutput = FileHandle.nullDevice
        worker.standardError = FileHandle.nullDevice
        worker.qualityOfService = .background
        do {
            try worker.run()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Helpers

    private static func parseID(_ raw: String) throws -> UUID {
        guard let uuid = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CLIError.usage("'\(raw)' is not a valid shared item ID.")
        }
        return uuid
    }

    private static func targetTitle(_ target: QuickDelivery.Target) -> String {
        switch target {
        case .whatsApp: "WhatsApp"
        case .whatsAppHD: "WhatsApp HD"
        case .instagramFeed: "Instagram Feed"
        case .instagramStory: "Instagram Story"
        case .fullSize: "Full Size"
        }
    }

    private static func referencedStylePaths(in edit: LibrarySnapshot.Edit) -> [String] {
        var tokens: [String] = []
        if let look = edit.look { tokens.append(look) }
        if let technical = edit.technical { tokens.append(technical) }
        if let layers = edit.styleLayers {
            tokens.append(contentsOf: layers.compactMap(\.styleKey))
        }
        var seen: Set<String> = []
        var paths: [String] = []
        for token in tokens where StockLook(rawValue: token) == nil {
            let url = URL(fileURLWithPath: token).standardizedFileURL
            let normalized = LibraryPathKey.normalizedFilePath(url.path)
            if seen.insert(normalized).inserted, FileManager.default.fileExists(atPath: url.path) {
                paths.append(url.path)
            }
        }
        return paths
    }

    private static func summaryJSON(_ resolved: ResolvedSharedItem) -> [String: Any] {
        let item = resolved.item
        return [
            "id": item.id.uuidString,
            "date": item.date.ISO8601Format(),
            "isVideo": item.isVideo,
            "kind": item.isVideo ? "video" : "photo",
            "originalPath": item.originalPath ?? NSNull(),
            "resolvedOriginalPath": resolved.resolvedOriginalURL?.path ?? NSNull(),
            "originalAvailable": resolved.isOriginalAvailable,
            "originalFileSize": item.originalFileSize ?? NSNull(),
            "captureDate": item.captureDate?.ISO8601Format() ?? NSNull(),
            "destinationID": item.destinationID ?? NSNull(),
            "destinationName": item.destinationName ?? NSNull(),
            "outputPaths": item.outputPaths,
            "existingOutputPaths": resolved.resolvedOutputURLs.map(\.path),
            "projectID": item.projectID?.uuidString ?? NSNull(),
            "projectPath": item.projectPath ?? NSNull(),
            "projectAvailable": resolved.resolvedProjectURL != nil,
            "thumbnailPath": resolved.thumbnailURL?.path ?? NSNull(),
            "hasKeptCopy": resolved.hasKeptCopy,
            "keptCopyPath": resolved.keptCopyURL?.path ?? NSNull(),
            "keptCopyBytes": resolved.keptCopyBytes ?? NSNull(),
        ]
    }
}
