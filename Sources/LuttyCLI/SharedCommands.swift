import Darwin
import Foundation
import os
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyUnify

/// Implements the `shared` CLI commands (`shared list`, `shared show`, `shared open`, `shared remove`)
/// and records completed CLI exports and camera deliveries into the shared app-global history store.
enum SharedCommands {
    static let copyWorkerFlag = "--shared-copy-worker"
    static let copyWorkerArguments = [copyWorkerFlag]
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
        let totalCopyBytes = await SharedHistoryStore.shared.totalCopiesBytes()
        return [
            "count": entries.count,
            "totalCopyBytes": totalCopyBytes,
            "items": entries.map(summaryJSON),
        ]
    }

    private static func show(_ command: Invocation) async throws -> [String: Any] {
        let id = try parseID(command.arguments[0])
        guard let item = await SharedHistoryStore.shared.item(id: id) else {
            throw CLIError.failed("E_NOT_FOUND", "No shared item matches '\(command.arguments[0])'.")
        }
        let sources = await SharedHistoryStore.shared.resolveSources(item)
        var resolved = sources[0]
        resolved.additionalResolvedSources = Array(sources.dropFirst())
        let totalCopyBytes = await SharedHistoryStore.shared.totalCopiesBytes()
        var result = summaryJSON(resolved)
        result["totalCopyBytes"] = totalCopyBytes
        result["edit"] = try json(item.edit.withoutBookmark())
        if let reel = item.reel { result["reel"] = try json(reel) }
        if item.reel != nil || !item.additionalSources.isEmpty {
            result["sources"] = try sources.map { source in
                var details = summaryJSON(source)
                details["edit"] = try json(source.item.edit.withoutBookmark())
                return details
            }
        }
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
        let entries = await SharedHistoryStore.shared.resolveSources(item)
        let version: SharedVersion
        do {
            version = try SharedVersion(item, resolved: entries)
        } catch {
            throw CLIError.failed("E_MEDIA", error.localizedDescription)
        }
        let originalURL = version.media[0]
        let restoredFromCopy = version.restored.contains(originalURL)

        let packageURL = ProjectWorkspaceBridge.packageURL(for: rawProjectPath)
        let projectName: String = {
            let stem = packageURL.deletingPathExtension().lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stem.isEmpty { return stem }
            return originalURL.deletingPathExtension().lastPathComponent
        }()
        var mediaRefs = ProjectPathResolver.makeMediaRefs(for: version.media, packageURL: packageURL)
        version.restoreSourceLinks(in: &mediaRefs)
        let manifest = ProjectManifest(
            name: projectName.isEmpty ? ProjectKind.mediaEdit.untitledName : projectName,
            kind: version.kind,
            mediaStorageMode: .referenced,
            mediaItems: mediaRefs,
            viewState: item.projectViewState(for: originalURL, selectedMediaID: mediaRefs.first?.id)
        )

        let externalStylePaths = version.edits.flatMap { referencedStylePaths(in: $0) }
        let editToSave = version.edits[0].withoutBookmark()

        let opened: OpenedProjectPackage
        do {
            let created = try await ProjectPackageStore.create(
                at: packageURL,
                manifest: manifest,
                exportConfiguration: item.versionConfiguration,
                batchState: ProjectBatchState(),
                overwrite: false,
                keepsReplaced: true
            )
            opened = try await ProjectPackageStore.complete(created) { opened in
                _ = try await ProjectWorkspaceBridge.readNewCameraFacts(of: version.media, in: opened.libraryStore)
                var batch = LibraryMutationBatch()
                for (index, url) in version.media.enumerated() {
                    var storedEdit = version.edits[index]
                    storedEdit.bookmark = SharedHistoryStore.createBookmark(for: url)
                    batch.setEdit(storedEdit, forFilePath: url.path)
                    if let moments = entries[index].item.moments {
                        batch.setMoments(.init(moments: moments, bookmark: storedEdit.bookmark), forFilePath: url.path)
                    }
                }
                if !externalStylePaths.isEmpty {
                    batch.styles = externalStylePaths
                }
                try await opened.libraryStore.saveMutations(batch)
                if let reel = version.reel {
                    try ProjectPackageStore.saveUnifyState(reel, in: opened.packageURL)
                    opened.unifyState = reel
                }
                if let clipSequence = version.sequence {
                    let sequences = ProjectClipSequences(restoring: clipSequence, for: originalURL)
                    try ProjectPackageStore.saveClipSequences(sequences, in: opened.packageURL)
                    opened.clips = sequences
                }
            }
            await opened.libraryStore.checkpointAndClose()
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
        // The project it was shared from needs the old place to relink the file. Until then, the next try finds the
        // file that was just put back.
        if restoredFromCopy, item.reel == nil, !entries[0].projectMayListOldPlace {
            _ = try? await SharedHistoryStore.shared.updateOriginal(id: item.id, url: originalURL)
        }

        return [
            "id": item.id.uuidString,
            "projectPath": opened.packageURL.path,
            "projectID": opened.manifest.id.uuidString,
            "originalPath": originalURL.path,
            "sourcePaths": version.media.map(\.path),
            "restoredPaths": version.restored.map(\.path),
            "restoredFromCopy": restoredFromCopy,
            "clipCount": item.clipSequence?.clips.count ?? NSNull(),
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
            try await refuseToDeleteLastOriginals(command, removing: nil)
            let cleared: Int
            do {
                cleared = try await SharedHistoryStore.shared.removeAllCopies()
            } catch {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            let remainingBytes = await SharedHistoryStore.shared.totalCopiesBytes()
            return [
                "removedCopies": cleared,
                "totalCopyBytes": remainingBytes,
            ]
        }
        guard let rawID = command.arguments.first else {
            throw CLIError.usage(command.command.usage)
        }
        let id = try parseID(rawID)
        guard await SharedHistoryStore.shared.item(id: id) != nil else {
            throw CLIError.failed("E_NOT_FOUND", "No shared item matches '\(rawID)'.")
        }
        try await refuseToDeleteLastOriginals(command, removing: id)
        if removeCopy {
            let removedCopy: Bool
            do {
                removedCopy = try await SharedHistoryStore.shared.removeCopy(id: id)
            } catch {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            let remainingBytes = await SharedHistoryStore.shared.totalCopiesBytes()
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

    /// Without `--confirm`, refuses to delete a kept copy that may be the last original. `nil` means every copy.
    private static func refuseToDeleteLastOriginals(_ command: Invocation, removing id: UUID?) async throws {
        guard command["confirm"] == nil else { return }
        let store = SharedHistoryStore.shared
        let last = await store.lastOriginals(removing: id)
        let message: String
        if id != nil, last.count > 1 {
            message = "This may delete the only copies of \(last.count) originals. Pass --confirm to delete them."
        } else if id != nil, let only = last.first {
            message = "The kept copy of ‘\(only.item.displayName)’ may be the only original left, because the original "
                + "is gone or isn’t connected. Pass --confirm to delete it."
        } else if !last.isEmpty {
            message = (last.count == 1 ? "1 of the kept copies may be the only original left"
                       : "\(last.count) of the kept copies may be the only originals left")
                + ", because originals are gone or aren’t connected. Pass --confirm to delete all copies."
        } else if id == nil, await store.hasUnlistedCopies() {
            message = "Some kept copies aren’t on the Shared list, and may be the only originals left. "
                + "Pass --confirm to delete all copies."
        } else {
            return
        }
        throw CLIError.failed("E_OPERATION", message)
    }

    // MARK: - Recording Completed CLI Shares

    static func recordReel(_ inputs: [SharedReelInput], options: UnifyOptions, output: URL,
                           projectID: UUID? = nil, projectPath: String? = nil,
                           projectMedia: [ProjectMediaRef]? = nil) async {
        guard let first = inputs.first else { return }
        let saved = await SharedHistoryStore.recordShareOffMain(
            source: first.url, outputs: [output], edit: first.edit,
            destinationID: options.canvas.rawValue, destinationName: "Reel · " + options.canvas.title,
            projectID: projectID, projectPath: projectPath,
            reel: ProjectUnifyState(commit: UnifyCommit(files: inputs.map(\.url), options: options)),
            reelInputs: inputs, projectMedia: projectMedia
        )
        await kickCopyWorker(for: saved)
    }

    /// Records a single completed queued export job (`export run`, `export quick`, `export retry`,
    /// `export batch`, `export split`, `export carousel`) into `SharedHistoryStore`. Never throws.
    static func recordCompletedJob(_ job: WorkspaceState.Job, outputs: [URL]) async {
        guard let recipe = job.recipe, !outputs.isEmpty else { return }
        let sourceURL = URL(fileURLWithPath: job.file)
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
        await kickCopyWorker(for: saved)
    }

    /// Records finished `project export` or `clips export` videos and photos into `SharedHistoryStore`. Never throws.
    static func recordProjectExport(
        source: URL,
        outputs: [URL],
        decision: Decision,
        presetID: String,
        projectID: UUID,
        projectPath: String,
        projectMedia: [ProjectMediaRef]? = nil,
        clipSequence: ClipSequence? = nil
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
            projectPath: projectPath,
            clipSequence: clipSequence, projectMedia: projectMedia
        )
        await kickCopyWorker(for: saved)
    }

    /// Records a completed `camera latest` photo into `SharedHistoryStore`. Never throws or fails the command.
    static func recordCameraLatest(
        source: URL,
        output: URL,
        decision: Decision,
        target: QuickDelivery.Target
    ) async {
        let realSource = source.mediaFile.standardizedFileURL
        let edit = ProjectWorkspaceBridge.libraryEdit(from: decision, preserving: nil)
        let saved = await SharedHistoryStore.recordShareOffMain(
            store: .shared,
            source: realSource,
            outputs: [output],
            edit: edit,
            destinationID: target.rawValue,
            destinationName: targetTitle(target),
            projectID: nil,
            projectPath: nil
        )
        await kickCopyWorker(for: saved)
    }

    /// Runs the detached `--shared-copy-worker` process in its own session, reading pending copies from
    /// `shared.json` without taking any file paths in `argv`.
    static func runCopyWorker() async {
        _ = Darwin.signal(SIGHUP, SIG_IGN)
        _ = Darwin.setpriority(PRIO_PROCESS, 0, 10)
        _ = await Task.detached(priority: .background) {
            await SharedOriginalCopies.drainPending(in: .shared)
        }.value
    }

    /// Launches a detached `--shared-copy-worker` in its own session (no paths in `argv`) so copying
    /// never delays or compares large files in the foreground; falls back inline only if spawning fails.
    private static func kickCopyWorker(for saved: SharedItem?) async {
        guard let saved, saved.needsCopies else { return }
        if !spawnDetachedCopyWorker() {
            await SharedOriginalCopies.drainPending(in: .shared)
        }
    }

    /// Workers this command started. One export can start many, and each stays in the process table until it is collected.
    private static let workers = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    private static func spawnDetachedCopyWorker() -> Bool {
        workers.withLock { running in running = running.filter { Darwin.waitpid($0, nil, WNOHANG) == 0 } }
        let executableURL = Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let executablePath = executableURL.path

        var actions: posix_spawn_file_actions_t? = nil
        guard Darwin.posix_spawn_file_actions_init(&actions) == 0 else { return false }
        defer { _ = Darwin.posix_spawn_file_actions_destroy(&actions) }
        guard Darwin.posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              Darwin.posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              Darwin.posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else {
            return false
        }

        var attr: posix_spawnattr_t? = nil
        guard Darwin.posix_spawnattr_init(&attr) == 0 else { return false }
        defer { _ = Darwin.posix_spawnattr_destroy(&attr) }
        let spawnFlags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard Darwin.posix_spawnattr_setflags(&attr, spawnFlags) == 0 else { return false }

        let argvStrings = [executablePath] + copyWorkerArguments
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        argv.append(nil)
        defer { for ptr in argv { free(ptr) } }

        let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        envp.append(nil)
        defer { for ptr in envp { free(ptr) } }

        var pid: pid_t = 0
        let rc = executablePath.withCString { execPath in
            Darwin.posix_spawn(&pid, execPath, &actions, &attr, argv, envp)
        }
        guard rc == 0 else { return false }
        let worker = pid
        workers.withLock { _ = $0.insert(worker) }
        return true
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
            "kind": item.reel != nil ? "reel" : (item.isVideo ? "video" : "photo"),
            "sourceCount": item.sources.count,
            "mediaID": item.mediaID?.uuidString ?? NSNull(),
            "sourceForID": item.sourceForID?.uuidString ?? NSNull(),
            "originalPath": item.originalPath ?? NSNull(),
            "virtualCopyName": item.virtualCopyName ?? NSNull(),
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
            "clipCount": item.clipSequence?.clips.count ?? NSNull(),
        ]
    }
}
