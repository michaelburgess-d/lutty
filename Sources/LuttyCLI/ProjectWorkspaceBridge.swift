import CoreGraphics
import Foundation
import LuttyCore
import LuttyComposite
import LuttyFoundation
import LuttyProject

/// What a new export does about location when the command doesn't say: the person's setting, except in a project
/// that leaves location out. A project always keeps its own choice, so the setting never adds location to it.
enum ExportLocationDefault {
    @TaskLocal static var projectLeavesOut = false

    static var choice: ExportLocationChoice { projectLeavesOut ? .omit : .current() }
}

/// Bridges `.luttyproj` directory packages with `LuttyCLI`'s `WorkspaceState` and `WorkspaceOperation`
/// under cross-process `.project.lock` locking, enforcing `ProjectKind` guardrails and persisting
/// mutations back to `edits.sqlite`, `project.json`, and sidecars.
enum ProjectWorkspaceBridge {

    // MARK: - Error Mapping & Kind Guardrails

    static func mapProjectError(_ error: Error) -> CLIError {
        if let cli = error as? CLIError {
            return cli
        }
        if let projectError = error as? ProjectError {
            switch projectError {
            case .projectLocked:
                return .failed("E_PROJECT_LOCKED", projectError.localizedDescription)
            case .kindMismatch:
                return .failed("E_PROJECT_KIND_MISMATCH", projectError.localizedDescription)
            case .invalidPackage, .corruptFile:
                return .failed("E_PROJECT", projectError.localizedDescription)
            case .unsupportedSchemaVersion, .unsupportedCapabilities:
                return .failed("E_PROJECT_UNSUPPORTED", projectError.localizedDescription)
            case .symlinkRejected:
                return .failed("E_PROJECT_SECURITY", projectError.localizedDescription)
            case .ioFailed:
                return .failed("E_IO", projectError.localizedDescription)
            }
        }
        if let libraryError = error as? LibraryStoreError {
            return .failed("E_PROJECT", libraryError.localizedDescription)
        }
        if let compositeError = error as? CompositeProjectError {
            switch compositeError {
            case .ioFailed:
                return .failed("E_IO", compositeError.localizedDescription)
            case .unsupportedVersion, .validationFailed:
                return .failed("E_INVALID", compositeError.localizedDescription)
            }
        }
        return .failed("E_OPERATION", error.localizedDescription)
    }

    static func packageURL(for path: String) -> URL {
        URL(fileURLWithPath: WorkspaceState.path(path))
    }

    private static let catalogOnlyCommands: Set<String> = [
        "unify styles",
        "composite layouts",
        "composite layout style list",
        "composite theme list",
        "composite theme show",
        "composite theme rename",
        "composite theme remove",
        "stream sizes",
        "stream help",
        "record devices",
        "export formats",
        "export presets",
        "export preset",
        "export presets save",
        "export presets rename",
        "export presets remove",
        "export sets list",
        "export sets show",
        "export sets save",
        "export sets remove",
    ]

    /// Composite commands that leave a project as it is, so they need no lock.
    static let readOnlyCompositeCommands: Set<String> = [
        "composite plan", "composite frame", "composite run", "composite layout inspect",
        "composite regions detect", "composite regions list", "composite chapter list",
        "composite theme save",
    ]

    static let workspaceOnlyExportCommands: Set<String> = [
        "export wait",
        "export cancel",
        "export retry",
        "export queue",
    ]

    /// Commands that make a picture or movie straight from a recording, with nobody covered.
    private static let rawPictureCommands: Set<String> = [
        "media cull proof",
        "media cull develop",
        "export run", "export quick", "export split", "export carousel", "export batch", "export frame", "export preview",
        "automation run", "automation preview", "media poster", "look preview", "look compare", "look thumbnails",
        "view render", "frames extract", "transport scrub", "export course", "mask export", "depth export",
    ]

    /// `validateCommandKind(_:for:)`, and refuses to show the recording itself while its Composite hides people.
    static func validateCommandKind(_ commandID: String, arguments: [String] = [], in opened: OpenedProjectPackage) throws {
        try validateCommandKind(commandID, for: opened.manifest)
        // Without a file to write, it only moves the playhead.
        if commandID == "transport scrub", arguments.count < 2 { return }
        guard opened.manifest.kind == .composite, let composite = opened.compositeProject, composite.hideIgnoredRegions,
              rawPictureCommands.contains(commandID),
              opened.resolvedMedia.contains(where: {
                  $0.resolvedURL.map { CompositeRegions.coversRawFile($0, in: composite) } ?? true
              }) else { return }
        throw CLIError.failed(
            "E_PRIVACY_CHECK",
            "Hide Participants is on, and `\(commandID)` uses the recording itself, with nobody covered. "
                + "Use `composite run`, `composite frame` or `project export`, or turn off Hide Participants."
        )
    }

    /// Enforces per-kind project guardrails identically to the app, throwing `E_PROJECT_KIND_MISMATCH`
    /// when a command targets a deliverable domain that does not belong to `manifest.kind`.
    static func validateCommandKind(_ commandID: String, for manifest: ProjectManifest) throws {
        if commandID.hasPrefix("spatial "), manifest.kind != .mediaEdit {
            throw CLIError.failed("E_PROJECT_KIND_MISMATCH", "3D needs a Photo & Video project.")
        }
        if catalogOnlyCommands.contains(commandID) {
            return
        }
        if commandID.hasPrefix("unify ") {
            guard manifest.kind == .reel else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a \(manifest.kind.displayName) project. "
                        + "Convert it with `project kind set reel` or create a new Reel project."
                )
            }
            return
        }
        if commandID.hasPrefix("collection ") {
            guard manifest.kind == .mediaEdit || manifest.kind == .reel else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a \(manifest.kind.displayName) project. "
                        + "Collections belong to Photo & Video and Reel projects."
                )
            }
            return
        }
        if commandID.hasPrefix("clips ") {
            guard manifest.kind.supportsClipSequences else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a \(manifest.kind.displayName) project. "
                        + "Clip sequences belong to Photo & Video and Reel projects."
                )
            }
            return
        }
        if commandID.hasPrefix("composite ") {
            guard manifest.kind == .composite else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a \(manifest.kind.displayName) project. "
                        + "Convert it with `project kind set composite` or create a new Talk & Composite project."
                )
            }
            return
        }
        if commandID.hasPrefix("stream ") {
            guard manifest.kind == .stream else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a \(manifest.kind.displayName) project. "
                        + "Convert it with `project kind set stream` or create a new Live Stream project."
                )
            }
            return
        }
        if commandID.hasPrefix("media copy ") {
            guard manifest.kind == .mediaEdit else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a \(manifest.kind.displayName) project. "
                        + "Virtual copies can only be made in a Photo & Video project."
                )
            }
            return
        }
        if commandID.hasPrefix("export ") {
            guard manifest.kind.supportsExportTab else {
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(manifest.name)' is a Live Stream project and outputs On Air rather than file export. "
                        + "Convert it with `project kind set edit` or spawn a Talk & Composite project from recorded takes."
                )
            }
            return
        }
    }

    // MARK: - Locked Package Session

    /// Acquires `.project.lock` (shared for read-only, exclusive for mutating), opens the package,
    /// executes `body`, and deterministically closes (or checkpoints and closes) `edits.sqlite`
    /// before releasing the lock.
    ///
    /// With `lastSavedIfOpen`, a project that Lutty has open is read without the lock, as it was last saved.
    static func withLockedProject<T>(
        at path: String,
        exclusive: Bool,
        timeout: Duration? = .seconds(2),
        lastSavedIfOpen: Bool = false,
        _ body: (inout OpenedProjectPackage) async throws -> T
    ) async throws -> T {
        let url = packageURL(for: path)
        let lock: ProjectPackageLockHandle?
        do {
            lock = try ProjectPackageStore.acquireLock(for: url, exclusive: exclusive, timeout: timeout)
        } catch ProjectError.projectLocked(_) where lastSavedIfOpen && !exclusive {
            lock = nil
        } catch {
            throw mapProjectError(error)
        }
        defer { lock?.release() }

        var opened: OpenedProjectPackage
        do {
            if lock == nil {
                opened = try await openLastSaved(at: url)
            } else {
                opened = try await ProjectPackageStore.open(at: url, readOnly: !exclusive)
            }
        } catch {
            throw mapProjectError(error)
        }

        do {
            let result = try await body(&opened)
            if exclusive {
                await opened.libraryStore.checkpointAndClose()
            } else {
                await opened.libraryStore.close()
            }
            return result
        } catch {
            if exclusive {
                await opened.libraryStore.checkpointAndClose()
            } else {
                await opened.libraryStore.close()
            }
            throw mapProjectError(error)
        }
    }

    /// Set once a command has read a project that is open in Lutty, whose latest edits may not be saved yet.
    @MainActor static var readLastSaved = false
    /// Set when an edit was saved in a project but updating `cli-history.json` failed.
    @MainActor static var historyWriteWarning: String?

    static let maximumHistoryBytes = 4 * 1024 * 1024

    private struct StoredProjectHistory: Codable {
        static let currentSchemaVersion = 1

        let schemaVersion: Int
        let projectID: UUID
        let packagePath: String
        let projectKind: ProjectKind
        let history: WorkspaceHistory
    }

    private enum LoadedProjectHistory {
        case absent
        case loaded(WorkspaceHistory, rawData: Data)
        case newerVersion
        case dropped
    }

    /// Opens a project that something else has the lock of. All of it is read again if any of it was saved meanwhile, so
    /// that the edits and the other files belong together.
    private static func openLastSaved(at url: URL) async throws -> OpenedProjectPackage {
        for _ in 0..<5 {
            let before = try savedFiles(in: url)
            let opened = try await ProjectPackageStore.open(at: url, readOnly: true, isInUse: true)
            if before[ProjectPackageLayout.editsDatabaseFileName] != nil { _ = try await opened.libraryStore.loadSnapshot() }
            if try savedFiles(in: url) == before {
                await MainActor.run { readLastSaved = true }
                return opened
            }
            await opened.libraryStore.close()
            try await Task.sleep(for: .milliseconds(200))
        }
        throw ProjectError.projectLocked(url.lastPathComponent)
    }

    /// Which files hold the project, and their state when last written.
    private static func savedFiles(in url: URL) throws -> [String: FileStatIdentity] {
        let edits = ProjectPackageLayout.editsDatabaseFileName
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" || [edits, edits + "-wal"].contains($0.lastPathComponent) }
        return Dictionary(uniqueKeysWithValues: files.compactMap { file in
            FileStatIdentity.stat(at: file).flatMap { $0.size == 0 ? nil : (file.lastPathComponent, $0) }
        })
    }

    // MARK: - Hydration (OpenedProjectPackage -> WorkspaceState)

    static func hydrateWorkspaceState(
        from opened: OpenedProjectPackage
    ) async throws -> (state: WorkspaceState, snapshot: LibrarySnapshot) {
        let hydrated = try await hydrateWorkspaceState(from: opened, includeHistory: false)
        return (hydrated.state, hydrated.snapshot)
    }

    private static func hydrateWorkspaceState(
        from opened: OpenedProjectPackage,
        includeHistory: Bool
    ) async throws -> (state: WorkspaceState, snapshot: LibrarySnapshot, loadedHistory: LoadedProjectHistory) {
        let snapshot: LibrarySnapshot
        do {
            snapshot = try await opened.libraryStore.loadSnapshot()
        } catch {
            throw mapProjectError(error)
        }

        var state = WorkspaceState()
        state.isProject = true

        if let folderURL = opened.resolvedLinkedFolder {
            state.folder = LibraryPathKey.normalizedFolderPath(folderURL.path)
        } else if let linked = opened.manifest.linkedFolder {
            state.folder = LibraryPathKey.normalizedFolderPath(linked.absolutePath)
        }

        var files: [String] = []
        var seenFiles: Set<String> = []
        var idToPath: [UUID: String] = [:]
        files.reserveCapacity(opened.resolvedMedia.count)

        for item in opened.resolvedMedia {
            let rawPath = item.resolvedURL?.path ?? item.updatedRef.absolutePath
            let normalized = LibraryPathKey.normalizedFilePath(rawPath)
            guard !normalized.isEmpty else { continue }
            idToPath[item.ref.id] = normalized
            if seenFiles.insert(normalized).inserted {
                files.append(normalized)
            }
        }
        state.files = files
        state.dropped = opened.resolvedMedia.compactMap { item in
            guard let path = idToPath[item.ref.id] else { return nil }
            let isLoose = item.ref.addedIndividually == true || state.folder.map {
                !LinkedFolderMedia.isInReach(
                    URL(fileURLWithPath: path), of: URL(fileURLWithPath: $0, isDirectory: true),
                    recursive: opened.manifest.linkedFolder?.includeSubfolders ?? false)
            } ?? false
            return isLoose ? path : nil
        }
        state.removed = opened.manifest.removedMedia.isEmpty ? nil : opened.manifest.removedMedia.map(\.path)

        // Other kinds of project use whole files, so a copy that an earlier kind left behind stays saved but unlisted.
        let copies = snapshot.edits.compactMap { path, edit in
            edit.virtualCopy.map { (LibraryPathKey.normalizedFilePath(path), $0) }
        }
        if !copies.isEmpty {
            state.virtualCopies = Dictionary(copies) { $1 }
            if opened.manifest.kind == .mediaEdit { state.showVirtualCopies() }
            for file in state.files {
                guard let id = VirtualCopyKey.parts(of: file)?.id else { continue }
                idToPath[id] = file
                seenFiles.insert(file)
            }
        }

        var selected: [String] = []
        if let selectedIDs = opened.batchState?.selectedMediaIDs, !selectedIDs.isEmpty {
            var seenSelected: Set<String> = []
            for id in selectedIDs {
                if let path = idToPath[id], seenFiles.contains(path), seenSelected.insert(path).inserted {
                    selected.append(path)
                }
            }
        }

        if let selectedID = opened.manifest.viewState.selectedMediaID,
           let currentPath = idToPath[selectedID],
           seenFiles.contains(currentPath) {
            state.current = currentPath
        } else {
            state.current = selected.first ?? files.first
        }

        if selected.isEmpty, let current = state.current {
            selected = [current]
        }
        state.selected = selected

        for (rawPath, edit) in snapshot.edits {
            let key = LibraryPathKey.normalizedFilePath(rawPath)
            state.decisions[key] = decision(from: edit)
        }

        if let momentsByFile = snapshot.momentsByFile, !momentsByFile.isEmpty {
            var hydratedMoments: [String: ClipMoments] = [:]
            for (rawPath, record) in momentsByFile where !record.moments.moments.isEmpty {
                hydratedMoments[LibraryPathKey.normalizedFilePath(rawPath)] = record.moments
            }
            if !hydratedMoments.isEmpty {
                state.momentsByFile = hydratedMoments
            }
        }

        if let marks = snapshot.marks, !marks.isEmpty {
            var hydratedMarks: [String: MediaMark] = [:]
            for (rawPath, mark) in marks where mark != .unmarked {
                hydratedMarks[LibraryPathKey.normalizedFilePath(rawPath)] = mark
            }
            if !hydratedMarks.isEmpty {
                state.marks = hydratedMarks
            }
        }

        if let cameraFacts = snapshot.cameraFacts, !cameraFacts.isEmpty {
            state.cameraFacts = Dictionary(cameraFacts.map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }) { $1 }
        }

        if let enhanceByFile = snapshot.enhanceByFile, !enhanceByFile.isEmpty {
            var hydratedEnhance: [String: EnhanceRecord] = [:]
            for (rawPath, record) in enhanceByFile where !record.isEmpty {
                hydratedEnhance[LibraryPathKey.normalizedFilePath(rawPath)] = record
            }
            if !hydratedEnhance.isEmpty {
                state.enhanceByFile = hydratedEnhance
            }
        }

        for (rawPath, edit) in snapshot.edits {
            if let saved = edit.snapshots { state.setSnapshots(saved, for: LibraryPathKey.normalizedFilePath(rawPath)) }
        }
        if let postNotes = snapshot.postNotes, !postNotes.isEmpty {
            var hydratedNotes: [String: PostNotes] = [:]
            for (rawPath, notes) in postNotes where !(notes.caption.isEmpty && notes.altText.isEmpty) {
                hydratedNotes[LibraryPathKey.normalizedFilePath(rawPath)] = notes
            }
            if !hydratedNotes.isEmpty {
                state.postNotes = hydratedNotes
            }
        }

        if !snapshot.defaults.isEmpty {
            var hydratedDefaults: [String: AdditionalCommands.Defaults] = [:]
            for (folderPath, settings) in snapshot.defaults {
                hydratedDefaults[LibraryPathKey.normalizedFolderPath(folderPath)] = defaults(from: settings)
            }
            state.folderDefaults = hydratedDefaults
        }

        if let inherited = snapshot.inheritedDefaults, !inherited.isEmpty {
            var hydratedInherited: [String: AdditionalCommands.Defaults] = [:]
            for (filePath, settings) in inherited {
                hydratedInherited[LibraryPathKey.normalizedFilePath(filePath)] = defaults(from: settings)
            }
            state.inheritedDefaults = hydratedInherited
        }

        if !snapshot.recentFolders.isEmpty {
            state.recentFolders = snapshot.recentFolders
        }
        state.placeNames = snapshot.placeNames
        state.profileGridOrder = snapshot.profileGridOrder
        state.cameraClocks = snapshot.cameraClocks

        if !snapshot.styles.isEmpty {
            ProjectStyles.importStyles(snapshot.styles.map(LibraryPathKey.normalizedFilePath), into: &state)
        }

        state.compositeProject = opened.compositeProject
        state.lastExport = opened.exportConfiguration.lastExport

        if let lastPage = opened.manifest.viewState.lastPage {
            state.view.page = WorkspaceState.ViewState.page(named: lastPage)
        } else {
            state.view.page = opened.manifest.kind.startingPageName
        }
        state.view.recordSection = opened.manifest.viewState.recordSection
            ?? opened.manifest.kind.defaultRecordSection?.rawValue

        if let sort = opened.manifest.viewState.mediaSort, !sort.isEmpty {
            state.filter.sort = sort
        }
        if let kind = opened.manifest.viewState.mediaKind, !kind.isEmpty {
            state.filter.kind = kind
        }
        if let search = opened.manifest.viewState.mediaSearch {
            state.filter.search = search
        }

        if let record = opened.recordState {
            if opened.manifest.kind == .stream || record.streamDisplayPreset != nil || record.streamRecordToo {
                var streamState = WorkspaceState.StreamState()
                if let preset = record.streamDisplayPreset, !preset.isEmpty {
                    streamState.preset = preset
                }
                streamState.recordToo = record.streamRecordToo
                state.stream = streamState
            }
            if !record.attachments.isEmpty {
                var attachments = WorkspaceState.RecordAttachmentsState()
                for (slotKey, ref) in record.attachments {
                    let resolved = ProjectPathResolver.resolve(
                        mediaRef: ref,
                        packageURL: opened.packageURL,
                        checkSymlinkEscape: true
                    )
                    let path = resolved.resolvedURL?.path ?? ref.absolutePath
                    switch slotKey {
                    case "background": attachments.background = path
                    case "content1": attachments.content1 = path
                    case "content2": attachments.content2 = path
                    default:
                        if slotKey.hasPrefix("overlay:") {
                            attachments.overlays.append(path)
                        }
                    }
                }
                state.recordAttachments = attachments
            }
        }

        let loadedHistory: LoadedProjectHistory
        if includeHistory {
            loadedHistory = loadProjectHistory(from: opened, listedFiles: Set(state.files))
            if case .loaded(let history, _) = loadedHistory {
                state.history = history
            }
        } else {
            loadedHistory = .absent
        }

        return (state, snapshot, loadedHistory)
    }

    // MARK: - Persistence (WorkspaceState -> OpenedProjectPackage)

    @discardableResult
    static func persistWorkspaceState(
        _ updated: WorkspaceState,
        previous: WorkspaceState,
        previousSnapshot: LibrarySnapshot,
        into opened: inout OpenedProjectPackage
    ) async throws -> Bool {
        var didWrite = false
        // 1. Diff and persist edits.sqlite mutations atomically.
        var batch = LibraryMutationBatch()

        var normalizedPreviousEdits: [String: LibrarySnapshot.Edit] = [:]
        for (rawPath, edit) in previousSnapshot.edits {
            normalizedPreviousEdits[LibraryPathKey.normalizedFilePath(rawPath)] = edit
        }
        let previousEdits = normalizedPreviousEdits
        // Snapshots are saved with the file's edit, so a file that has some keeps one even with its edits reset.
        var snapshots: [String: [EditSnapshot]] = [:]
        var decisions = updated.decisions
        for (file, saved) in updated.editSnapshots ?? [:] {
            snapshots[LibraryPathKey.normalizedFilePath(file)] = saved
            if decisions[file] == nil { decisions[file] = updated.decision(file) }
        }
        let savedSnapshots = snapshots
        // So does a virtual copy, which is saved only as an edit.
        let copies = updated.virtualCopies ?? [:]
        for file in copies.keys where decisions[file] == nil { decisions[file] = updated.decision(file) }
        // A row with fields written by a newer Lutty stays even when known edits return to default.
        let listedFiles = Set(updated.files)
        for (key, edit) in previousEdits where !edit.unknownFields.isEmpty && decisions[key] == nil && listedFiles.contains(key) {
            decisions[key] = updated.decision(key)
        }
        // Compare converted edits rather than decisions, so that a row in an older form is still rewritten.
        let converted = concurrentMap(Array(decisions), width: 4, minimumCount: 256) { entry in
            let key = LibraryPathKey.normalizedFilePath(entry.key)
            var edit = libraryEdit(from: entry.value, preserving: previousEdits[key])
            edit.snapshots = savedSnapshots[key]
            edit.virtualCopy = copies[key]
            return (key: key, edit: edit, isChanged: previousEdits[key] != edit)
        }
        var nextEdits: [String: (edit: LibrarySnapshot.Edit, isChanged: Bool)] = [:]
        nextEdits.reserveCapacity(converted.count)
        for item in converted { nextEdits[item.key] = (item.edit, item.isChanged) }
        for (key, next) in nextEdits where next.isChanged {
            batch.setEdit(next.edit, forFilePath: key)
        }
        for key in normalizedPreviousEdits.keys where nextEdits[key] == nil {
            batch.removeEdit(forFilePath: key)
        }

        var normalizedPreviousMoments: [String: LibrarySnapshot.MomentRecord] = [:]
        for (rawPath, record) in previousSnapshot.momentsByFile ?? [:] {
            normalizedPreviousMoments[LibraryPathKey.normalizedFilePath(rawPath)] = record
        }
        var nextMoments: [String: LibrarySnapshot.MomentRecord] = [:]
        for (rawPath, moments) in updated.momentsByFile ?? [:] where !moments.moments.isEmpty {
            let key = LibraryPathKey.normalizedFilePath(rawPath)
            nextMoments[key] = LibrarySnapshot.MomentRecord(
                moments: moments,
                bookmark: normalizedPreviousMoments[key]?.bookmark
            )
        }
        for (key, record) in nextMoments {
            if normalizedPreviousMoments[key] != record {
                batch.setMoments(record, forFilePath: key)
            }
        }
        for key in normalizedPreviousMoments.keys where nextMoments[key] == nil {
            batch.removeMoments(forFilePath: key)
        }

        var normalizedPreviousMarks: [String: MediaMark] = [:]
        for (rawPath, mark) in previousSnapshot.marks ?? [:] where mark != .unmarked {
            normalizedPreviousMarks[LibraryPathKey.normalizedFilePath(rawPath)] = mark
        }
        var nextMarks: [String: MediaMark] = [:]
        for (rawPath, mark) in updated.marks ?? [:] where mark != .unmarked {
            nextMarks[LibraryPathKey.normalizedFilePath(rawPath)] = mark
        }
        for (key, mark) in nextMarks {
            if normalizedPreviousMarks[key] != mark {
                batch.setMark(mark, forFilePath: key)
            }
        }
        for key in normalizedPreviousMarks.keys where nextMarks[key] == nil {
            batch.setMark(.unmarked, forFilePath: key)
        }

        let previousFacts = Dictionary((previousSnapshot.cameraFacts ?? [:]).map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }) { $1 }
        let nextFacts = Dictionary((updated.cameraFacts ?? [:]).map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }) { $1 }
        for (key, facts) in nextFacts where previousFacts[key] != facts { batch.setCameraFacts(facts, forFilePath: key) }
        for key in previousFacts.keys where nextFacts[key] == nil { batch.removeCameraFacts(forFilePath: key) }

        var normalizedPreviousEnhance: [String: EnhanceRecord] = [:]
        for (rawPath, record) in previousSnapshot.enhanceByFile ?? [:] where !record.isEmpty {
            normalizedPreviousEnhance[LibraryPathKey.normalizedFilePath(rawPath)] = record
        }
        var nextEnhance: [String: EnhanceRecord] = [:]
        for (rawPath, record) in updated.enhanceByFile ?? [:] where !record.isEmpty {
            nextEnhance[LibraryPathKey.normalizedFilePath(rawPath)] = record
        }
        for (key, record) in nextEnhance {
            if normalizedPreviousEnhance[key] != record {
                batch.setEnhance(record, forFilePath: key)
            }
        }
        for key in normalizedPreviousEnhance.keys where nextEnhance[key] == nil {
            batch.setEnhance(EnhanceRecord(), forFilePath: key)
        }

        var normalizedPreviousNotes: [String: PostNotes] = [:]
        for (rawPath, notes) in previousSnapshot.postNotes ?? [:] where !(notes.caption.isEmpty && notes.altText.isEmpty) {
            normalizedPreviousNotes[LibraryPathKey.normalizedFilePath(rawPath)] = notes
        }
        var nextNotes: [String: PostNotes] = [:]
        for (rawPath, notes) in updated.postNotes ?? [:] where !(notes.caption.isEmpty && notes.altText.isEmpty) {
            nextNotes[LibraryPathKey.normalizedFilePath(rawPath)] = notes
        }
        for (key, notes) in nextNotes {
            if normalizedPreviousNotes[key] != notes {
                batch.setPostNotes(notes, forFilePath: key)
            }
        }
        for key in normalizedPreviousNotes.keys where nextNotes[key] == nil {
            batch.removePostNotes(forFilePath: key)
        }

        var normalizedPreviousDefaults: [String: LibrarySnapshot.FolderSettings] = [:]
        for (rawFolder, settings) in previousSnapshot.defaults {
            normalizedPreviousDefaults[LibraryPathKey.normalizedFolderPath(rawFolder)] = settings
        }
        var nextDefaults: [String: LibrarySnapshot.FolderSettings] = [:]
        for (rawFolder, settings) in updated.folderDefaults ?? [:] {
            let key = LibraryPathKey.normalizedFolderPath(rawFolder)
            nextDefaults[key] = folderSettings(from: settings, preserving: normalizedPreviousDefaults[key])
        }
        for (key, settings) in nextDefaults {
            if normalizedPreviousDefaults[key] != settings {
                batch.setFolderDefaults(settings, forFolderPath: key)
            }
        }
        for key in normalizedPreviousDefaults.keys where nextDefaults[key] == nil {
            batch.removeFolderDefaults(forFolderPath: key)
        }

        var normalizedPreviousInherited: [String: LibrarySnapshot.FolderSettings] = [:]
        for (rawFile, settings) in previousSnapshot.inheritedDefaults ?? [:] {
            normalizedPreviousInherited[LibraryPathKey.normalizedFilePath(rawFile)] = settings
        }
        var nextInherited: [String: LibrarySnapshot.FolderSettings] = [:]
        for (rawFile, settings) in updated.inheritedDefaults ?? [:] {
            let key = LibraryPathKey.normalizedFilePath(rawFile)
            nextInherited[key] = folderSettings(from: settings, preserving: normalizedPreviousInherited[key])
        }
        for (key, settings) in nextInherited {
            if normalizedPreviousInherited[key] != settings {
                batch.setInheritedDefaults(settings, forFilePath: key)
            }
        }
        for key in normalizedPreviousInherited.keys where nextInherited[key] == nil {
            batch.removeInheritedDefaults(forFilePath: key)
        }

        let nextStyles = updated.looks.map { LibraryPathKey.normalizedFilePath($0.path) }
        if nextStyles != previousSnapshot.styles {
            batch.styles = nextStyles
        }
        if updated.placeNames != previousSnapshot.placeNames {
            batch.replacePlaceNames = .some(updated.placeNames)
        }
        if updated.profileGridOrder != previousSnapshot.profileGridOrder {
            batch.profileGridOrder = .some(updated.profileGridOrder)
        }
        if updated.cameraClocks != previousSnapshot.cameraClocks {
            batch.cameraClocks = .some(updated.cameraClocks)
        }
        if let recent = updated.recentFolders, recent != previousSnapshot.recentFolders {
            batch.recentFolders = recent
        }
        if updated.view.page != previousSnapshot.page {
            batch.page = .some(Optional(updated.view.page))
        }

        if !batch.isEmpty {
            try await opened.libraryStore.saveMutations(batch)
            didWrite = true
        }

        // 2. Reconcile manifest mediaItems, linkedFolder, and viewState -> project.json.
        var existingByPath: [String: ProjectMediaRef] = [:]
        for resolved in opened.resolvedMedia {
            let ref = resolved.updatedRef
            let absKey = LibraryPathKey.normalizedFilePath(ref.absolutePath)
            if !absKey.isEmpty { existingByPath[absKey] = ref }
            if let resolvedURL = resolved.resolvedURL {
                let resolvedKey = LibraryPathKey.normalizedFilePath(resolvedURL.path)
                if !resolvedKey.isEmpty { existingByPath[resolvedKey] = ref }
            }
        }

        var nextMediaItems: [ProjectMediaRef] = []
        var pathToID: [String: UUID] = [:]
        var seenPaths: Set<String> = []
        nextMediaItems.reserveCapacity(updated.files.count)

        let nextPaths = updated.files.map(LibraryPathKey.normalizedFilePath).filter {
            !$0.isEmpty && !VirtualCopyKey.isCopy($0) && seenPaths.insert($0).inserted
        }
        let newPaths = nextPaths.filter { existingByPath[$0] == nil }
        let newRefs = ProjectPathResolver.makeMediaRefs(
            for: newPaths.map { URL(fileURLWithPath: $0) }, packageURL: opened.packageURL)
        for (path, ref) in zip(newPaths, newRefs) { existingByPath[path] = ref }
        let previousFiles = Set(previous.files)
        let individual = Set((updated.folder == nil ? updated.files.filter { !previousFiles.contains($0) } : updated.dropped)
            .map(LibraryPathKey.normalizedFilePath))
        for path in nextPaths {
            guard var ref = existingByPath[path] else { continue }
            if individual.contains(path) { ref.addedIndividually = true }
            nextMediaItems.append(ref)
            pathToID[path] = ref.id
        }
        // A selected copy is saved by its own ID.
        for path in updated.files.map(LibraryPathKey.normalizedFilePath) {
            if let id = VirtualCopyKey.parts(of: path)?.id { pathToID[path] = id }
        }

        var nextManifest = opened.manifest
        nextManifest.mediaItems = nextMediaItems
        let removed = Set(updated.removed ?? [])
        nextManifest.removedMedia = RemovedProjectMedia.list(
            opened.manifest.removedMedia.filter { removed.contains($0.path) }, without: updated.files)

        if updated.folder != previous.folder {
            if let folderPath = updated.folder {
                nextManifest.linkedFolder = ProjectPathResolver.makeFolderRef(
                    for: URL(fileURLWithPath: folderPath),
                    packageURL: opened.packageURL,
                    includeSubfolders: opened.manifest.linkedFolder?.includeSubfolders ?? false
                )
            } else {
                nextManifest.linkedFolder = nil
            }
        }

        nextManifest.viewState.lastPage = updated.view.page
        nextManifest.viewState.recordSection = updated.view.recordSection
        nextManifest.viewState.mediaSort = updated.filter.sort
        nextManifest.viewState.mediaKind = updated.filter.kind
        nextManifest.viewState.mediaSearch = updated.filter.search.isEmpty ? nil : updated.filter.search
        nextManifest.viewState.selectedMediaID = updated.current.flatMap {
            pathToID[LibraryPathKey.normalizedFilePath($0)]
        }

        if nextManifest != opened.manifest {
            nextManifest.modifiedAt = Date()
            try ProjectPackageStore.saveManifest(nextManifest, in: opened.packageURL)
            // The command is about to close the package, so `resolvedMedia` keeps describing it as it was opened.
            opened.manifest = nextManifest
            didWrite = true
        }

        // 3. Persist batch.json (selection IDs).
        let nextSelectedIDs: [UUID] = updated.selected.compactMap {
            pathToID[LibraryPathKey.normalizedFilePath($0)]
        }
        let previousSelectedIDs = opened.batchState?.selectedMediaIDs ?? []
        if nextSelectedIDs != previousSelectedIDs {
            var nextBatch = opened.batchState ?? ProjectBatchState()
            nextBatch.selectedMediaIDs = nextSelectedIDs
            try ProjectPackageStore.saveBatchState(nextBatch, in: opened.packageURL)
            opened.batchState = nextBatch
            didWrite = true
        }

        // 4. Persist composite.json when updated.
        if updated.compositeProject != opened.compositeProject, let composite = updated.compositeProject {
            try ProjectPackageStore.saveCompositeProject(composite, in: opened.packageURL)
            opened.compositeProject = composite
            didWrite = true
        }

        // 5. Persist export.json when lastExport changed.
        if updated.lastExport != previous.lastExport, let lastExport = updated.lastExport {
            let previousExport = opened.exportConfiguration
            try saveLastExport(lastExport, into: &opened)
            if opened.exportConfiguration != previousExport { didWrite = true }
        }

        // 6. Persist record.json when stream or record attachments changed.
        if updated.stream != previous.stream || updated.recordAttachments != previous.recordAttachments {
            var nextRecord = opened.recordState ?? ProjectRecordState()
            if let stream = updated.stream {
                nextRecord.streamDisplayPreset = stream.preset
                nextRecord.streamRecordToo = stream.recordToo
            }
            if let attachments = updated.recordAttachments {
                var refs: [String: ProjectMediaRef] = [:]
                if let bg = attachments.background {
                    refs["background"] = ProjectPathResolver.makeMediaRef(
                        for: URL(fileURLWithPath: bg),
                        packageURL: opened.packageURL,
                        roleHint: "background"
                    )
                }
                if let c1 = attachments.content1 {
                    refs["content1"] = ProjectPathResolver.makeMediaRef(
                        for: URL(fileURLWithPath: c1),
                        packageURL: opened.packageURL,
                        roleHint: "content1"
                    )
                }
                if let c2 = attachments.content2 {
                    refs["content2"] = ProjectPathResolver.makeMediaRef(
                        for: URL(fileURLWithPath: c2),
                        packageURL: opened.packageURL,
                        roleHint: "content2"
                    )
                }
                for (index, overlay) in attachments.overlays.enumerated() {
                    refs["overlay:\(index)"] = ProjectPathResolver.makeMediaRef(
                        for: URL(fileURLWithPath: overlay),
                        packageURL: opened.packageURL,
                        roleHint: "overlay"
                    )
                }
                nextRecord.attachments = refs
            }
            try ProjectPackageStore.saveRecordState(nextRecord, in: opened.packageURL)
            opened.recordState = nextRecord
            didWrite = true
        }
        return didWrite
    }

    // MARK: - Persisted CLI History Journal

    private static func historyFileURL(in packageURL: URL) -> URL {
        packageURL.standardizedFileURL.appending(path: ProjectPackageLayout.cliHistoryFileName)
    }

    static func removeProjectHistoryIfPresent(in packageURL: URL) {
        try? ProjectPackageStore.removeRegularFileNoFollowIfPresent(at: historyFileURL(in: packageURL))
    }

    private static func loadProjectHistory(
        from opened: OpenedProjectPackage,
        listedFiles: Set<String>
    ) -> LoadedProjectHistory {
        let fileURL = historyFileURL(in: opened.packageURL)
        let data: Data
        do {
            guard let read = try ProjectPackageStore.readRegularFileNoFollowIfPresent(
                at: fileURL,
                fileName: ProjectPackageLayout.cliHistoryFileName,
                maxBytes: maximumHistoryBytes
            ) else {
                return .absent
            }
            data = read
        } catch {
            return .dropped
        }
        struct VersionProbe: Decodable { let schemaVersion: Int }
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           probe.schemaVersion > StoredProjectHistory.currentSchemaVersion {
            return .newerVersion
        }
        guard opened.pathRemap.isEmpty else {
            return .dropped
        }
        let expectedPath = LibraryPathKey.normalizedFolderPath(opened.packageURL.standardizedFileURL.path)
        guard let stored = try? JSONDecoder().decode(StoredProjectHistory.self, from: data),
              stored.schemaVersion == StoredProjectHistory.currentSchemaVersion,
              stored.projectID == opened.manifest.id,
              stored.packagePath == expectedPath,
              stored.projectKind == opened.manifest.kind,
              stored.history.isValidForProject(listedFiles: listedFiles) else {
            return .dropped
        }
        return .loaded(stored.history, rawData: data)
    }

    private static func encodeProjectHistoryFitting(
        _ history: WorkspaceHistory,
        for opened: OpenedProjectPackage
    ) throws -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let packagePath = LibraryPathKey.normalizedFolderPath(opened.packageURL.standardizedFileURL.path)
        var candidate = history
        while !candidate.isEmpty {
            var data = try encoder.encode(StoredProjectHistory(
                schemaVersion: StoredProjectHistory.currentSchemaVersion,
                projectID: opened.manifest.id,
                packagePath: packagePath,
                projectKind: opened.manifest.kind,
                history: candidate
            ))
            data.append(0x0A)
            if data.count <= maximumHistoryBytes {
                return data
            }
            guard candidate.dropOldest() else { return nil }
        }
        return nil
    }

    /// Saves or removes `cli-history.json` under the caller's exclusive lock.
    /// If writing fails, removes any stale journal and records a warning without losing the edit.
    private static func persistProjectHistory(
        updated: WorkspaceState,
        previous: WorkspaceState,
        loaded: LoadedProjectHistory,
        forceDrop: Bool,
        in opened: OpenedProjectPackage
    ) async {
        let fileURL = historyFileURL(in: opened.packageURL)
        let prepared = forceDrop ? nil : updated.history?.preparedForProject(listedFiles: Set(updated.files))
        do {
            if let prepared, let encoded = try encodeProjectHistoryFitting(prepared, for: opened) {
                if case .loaded(_, let rawData) = loaded, rawData == encoded {
                    return
                }
                try ProjectPackageStore.writePrivateAtomicData(encoded, to: fileURL, in: opened.packageURL.standardizedFileURL)
            } else {
                switch loaded {
                case .absent:
                    return
                case .newerVersion where prepared == nil && !forceDrop && Set(updated.files) == Set(previous.files):
                    return
                case .loaded, .dropped, .newerVersion:
                    try ProjectPackageStore.removeRegularFileNoFollowIfPresent(at: fileURL)
                }
            }
        } catch {
            try? ProjectPackageStore.removeRegularFileNoFollowIfPresent(at: fileURL)
            let message = "The edit was saved, but CLI undo history could not be written: \(error.localizedDescription)"
            await MainActor.run { historyWriteWarning = message }
        }
    }

    // MARK: - Executing Existing CLI Commands Against --project

    /// Runs any non-`project` CLI command against a `.luttyproj` package, enforcing kind guardrails,
    /// acquiring the appropriate `.project.lock`, hydrating `WorkspaceState`, and persisting mutations back.
    static func run(_ command: Invocation, projectPath: String) async throws -> Any {
        try await ExportLocationDefault.$projectLeavesOut.withValue(projectLeavesOutLocation(projectPath)) {
            try await runCommand(command, projectPath: projectPath)
        }
    }

    /// Whether the project's own export settings leave location out. A project that can't be read says no here:
    /// the command itself then reports why.
    private static func projectLeavesOutLocation(_ projectPath: String) -> Bool {
        let file = packageURL(for: projectPath).appending(path: ProjectPackageLayout.exportConfigFileName)
        guard let data = try? Data(contentsOf: file),
              let configuration = try? JSONDecoder().decode(ProjectExportConfiguration.self, from: data)
        else { return false }
        return configuration.mediaEdit.stripGPS
    }

    private static func runCommand(_ command: Invocation, projectPath: String) async throws -> Any {
        let id = command.command.id

        if id == "workspace init" {
            throw CLIError.usage("Use `project init` instead of `workspace init` for .luttyproj packages.")
        }

        // Domain subcommand routers that normally take a workspace file path.
        if id.hasPrefix("unify ") {
            if id == "unify styles" {
                return try await UnifyCommands.run(command, workspace: nil)
            }
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: false) { tempPath, manifest in
                try await UnifyCommands.run(command, workspace: tempPath, project: manifest,
                                            projectPath: packageURL(for: projectPath).path)
            }
        }
        if id.hasPrefix("composite ") {
            if id == "composite layouts" || id == "composite layout style list"
                || CompositeThemeCommands.storeOnlyCommandIDs.contains(id) {
                return try await CompositeCommands.run(command, workspace: nil)
            }
            let mutating = !readOnlyCompositeCommands.contains(id)
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: mutating) { tempPath, _ in
                try await CompositeCommands.run(command, workspace: tempPath)
            }
        }
        if id.hasPrefix("stream ") {
            if id == "stream sizes" || id == "stream help" {
                return try StreamCommands.run(command, workspace: nil)
            }
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: false) { tempPath, _ in
                try StreamCommands.run(command, workspace: tempPath)
            }
        }
        if id.hasPrefix("record ") {
            if id == "record attach" {
                return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: true) { tempPath, _ in
                    try await RecordCommands.run(command, workspace: tempPath)
                }
            }
            return try await RecordCommands.run(command, workspace: nil)
        }
        if id.hasPrefix("camera ") {
            return try await CameraCommands.run(command, workspace: nil)
        }
        if id.hasPrefix("generate ") {
            let mutating = id == "generate download" && command["import"] != nil
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: mutating) { tempPath, _ in
                try await GenerationCommands.run(command, workspace: tempPath)
            }
        }
        if id == "palette search" {
            return try await withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
                let (state, _) = try await hydrateWorkspaceState(from: opened)
                return try AdditionalCommands.paletteSearch(command, state: state)
            }
        }
        if id == "ui action" {
            return try await withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
                let (state, _) = try await hydrateWorkspaceState(from: opened)
                return try await AdditionalCommands.uiAction(command, state: state)
            }
        }

        if id == "media places", command["resolve"] != nil, command["clear"] != nil {
            throw CLIError.usage("Use either --resolve or --clear, not both.")
        }
        if workspaceOnlyExportCommands.contains(id) {
            throw CLIError.usage("Background export queue commands require --workspace FILE. Use `project export` with --project.")
        }

        // Read streamed manifests before acquiring `.project.lock`.
        let file = id.hasPrefix("automation ") ? command["file"] : nil
        let source = command["files-from"]
        guard [source, file, command["scope"]].compactMap({ $0 }).count <= 1 else {
            throw CLIError.usage("Choose one of --files-from, --file, or --scope.")
        }
        let manifest = try source.map(BatchInput.paths(from:)) ?? file.map { [WorkspaceState.path($0)] }

        let batchExport = id == "export batch" || id == "automation run"
        let isQueuedExport = (id == "export run" || id == "export quick" || id == "export split"
            || id == "export carousel" || batchExport) && command["dry-run"] == nil
        if isQueuedExport {
            if command["enqueue"] != nil {
                throw CLIError.usage("--enqueue is only supported with --workspace FILE; omit --enqueue or use `project export` with --project.")
            }
            return try await runSynchronousExportUnderProject(
                command,
                projectPath: projectPath,
                manifestFiles: manifest
            )
        }

        let isReadOnly = isReadOnlyForProject(command)
        if isReadOnly {
            let needsHistory = id == "history list" || id == "workspace status"
            return try await withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
                try validateCommandKind(id, arguments: command.arguments, in: opened)
                let (state, _, _) = try await hydrateWorkspaceState(from: opened, includeHistory: needsHistory)
                return try await WorkspaceOperation(
                    command: command,
                    state: state,
                    manifestFiles: manifest,
                    mediaFingerprints: mediaFingerprints(in: opened),
                    projectPackageURL: id.hasPrefix("spatial ") ? opened.packageURL : nil
                ).run().0
            }
        }

        // Warm caches under a shared snapshot before acquiring the exclusive lock.
        var shotMatchWarm: ShotMatchCacheWarmResult?
        if id == "media cull auto-pick" || id == "media cull suggest" || id == "media cull reject-flagged"
            || (id == "media versions" && !MediaVersionsCommands.isReadOnly(command))
            || (id == "media moments keep-only" && command["dry-run"] == nil)
            || (id == "grade match apply" && command["dry-run"] == nil && command["no-cache"] == nil) {
            let warmState = try await withLockedProject(at: projectPath, exclusive: false) { opened -> WorkspaceState in
                try validateCommandKind(id, arguments: command.arguments, in: opened)
                return try await hydrateWorkspaceState(from: opened).state
            }
            if id == "media cull auto-pick" || id == "media cull suggest" || id == "media cull reject-flagged" {
                try await CullCommands.warmCache(command, state: warmState)
            } else if id == "media versions" {
                try await MediaVersionsCommands.warmCache(command, state: warmState)
            } else if id == "media moments keep-only" {
                try await MomentCommands.warmCache(command, state: warmState)
            } else if id == "grade match apply" {
                shotMatchWarm = try await WorkspaceOperation(command: command, state: warmState).warmShotMatchCache()
            }
        }

        var pendingAnalysis: (state: WorkspaceState, candidates: [String])?
        let result: Any = try await withLockedProject(at: projectPath, exclusive: true) { opened in
            try validateCommandKind(id, arguments: command.arguments, in: opened)
            let (state, snapshot, loadedHistory) = try await hydrateWorkspaceState(from: opened, includeHistory: true)
            let operation = WorkspaceOperation(
                command: command,
                state: state,
                manifestFiles: manifest,
                shotMatchWarm: shotMatchWarm,
                mediaFingerprints: mediaFingerprints(in: opened),
                projectPackageURL: opened.packageURL
            )
            let (output, update) = try await operation.run()
            if var update {
                var before = (state: state, snapshot: snapshot)
                let moves = relinkedFiles(id, output: output)
                if !moves.isEmpty {
                    // The project moves everything that names the files as one change. What is left is saved after it.
                    do {
                        try await ProjectRelink.perform(moves, in: &opened)
                    } catch let refusal as ProjectRelinkRefusal {
                        throw CLIError.failed("E_MEDIA", refusal.reason)
                    }
                    before = try await hydrateWorkspaceState(from: opened)
                    update.compositeProject = before.state.compositeProject
                    update.recordAttachments = before.state.recordAttachments
                    // An edit can name other files, such as the one its colours were matched to.
                    update.decisions = before.state.decisions
                    update.editSnapshots = before.state.editSnapshots
                    update.virtualCopies = before.state.virtualCopies
                    update.history = nil
                } else if !id.hasPrefix("history "), command["dry-run"] == nil {
                    // `edits.sqlite` does not store `autoBiasBaseline`, so keep recorded Auto deltas aligned with what reloads.
                    for key in update.decisions.keys {
                        update.decisions[key]?.autoBiasBaseline = nil
                    }
                    try WorkspaceHistory.recording(command: command, output: output, before: state, after: &update)
                }
                if !update.spatialChanges.isEmpty {
                    try validateCommandKind("spatial edit", for: opened.manifest)
                    if id.hasPrefix("spatial ") {
                        guard let history = update.history?.preparedForProject(listedFiles: Set(update.files)),
                              try encodeProjectHistoryFitting(history, for: opened) != nil else {
                            throw CLIError.failed("E_HISTORY", "This 3D edit is too large for Undo. Use fewer views.")
                        }
                    }
                    try SpatialChange.apply(update.spatialChanges, in: opened.packageURL)
                }
                let didPersist: Bool
                if id.hasPrefix("spatial ") {
                    didPersist = !update.spatialChanges.isEmpty
                } else {
                    didPersist = try await persistWorkspaceState(
                        update, previous: before.state, previousSnapshot: before.snapshot, into: &opened)
                }
                // An undo can find its change already made, and still has to move to redo.
                if command["dry-run"] == nil, didPersist || !moves.isEmpty || id == "history undo" || id == "history redo" {
                    await persistProjectHistory(
                        updated: update,
                        previous: state,
                        loaded: loadedHistory,
                        forceDrop: !moves.isEmpty,
                        in: opened
                    )
                }
                if ["media open", "media add", "media drop"].contains(id) {
                    let candidates = WorkspaceOperation.folderAnalysisCandidates(
                        command: command,
                        before: state,
                        after: update
                    )
                    if !candidates.isEmpty {
                        pendingAnalysis = (update, candidates)
                    }
                }
            }
            return output
        }

        if let pendingAnalysis, var response = result as? [String: Any] {
            let urls = pendingAnalysis.candidates.map { URL(fileURLWithPath: $0) }
            let runner = FolderAnalysisRunner(cache: AnalysisCache.shared)
            let report = await runner.run(
                urls: urls,
                inputProfileForURL: CullCommands.inputProfileResolver(for: urls, state: pendingAnalysis.state)
            )
            response["analysis"] = try json(report)
            return response
        }

        return result
    }

    /// The files a command relinked, from its result.
    private static func relinkedFiles(_ id: String, output: Any) -> [ProjectRelink.Move] {
        WorkspaceHistory.relinkedFiles(id, output: output).map {
            .init(missing: URL(fileURLWithPath: $0.from), replacement: URL(fileURLWithPath: $0.to))
        }
    }

    /// What the project recorded about its files, by the path the command sees.
    private static func mediaFingerprints(in opened: OpenedProjectPackage) -> [String: UnifyFileFingerprint] {
        let recorded = opened.resolvedMedia.compactMap { item in
            item.updatedRef.fingerprint.map {
                (LibraryPathKey.normalizedFilePath(item.resolvedURL?.path ?? item.updatedRef.absolutePath), $0)
            }
        }
        return Dictionary(recorded, uniquingKeysWith: { first, _ in first })
    }

    static func isReadOnlyForProject(_ command: Invocation) -> Bool {
        if LuttyCLI.isReadOnlySnapshot(command) { return true }
        let id = command.command.id
        if id == "timeline covers", command.arguments.isEmpty, command["track"] == nil { return true }
        let batchExport = id == "export batch" || id == "automation run"
        if id == "automation dry-run" || (id == "export carousel" && command["dry-run"] != nil) {
            return true
        }
        if id == "media info" || id == "export plan" || id == "automation preview"
            || (id == "view layout" && command["inspector-width"] == nil) || id == "audio waveform"
            || (batchExport && command["dry-run"] != nil) {
            return true
        }
        if id == "workspace status" || id == "workspace recent" || id == "debug info"
            || id == "media missing list" || id == "media poster"
            || id == "look list" || id == "look inspect" || id == "look thumbnails"
            || id == "look preview" || id == "look compare" || id == "view render"
            || id == "grade show" || id == "grade analyze"
            || id == "export frame" || id == "export preview"
            || id == "cache stats" || id == "cache clear" || id == "cache benchmark"
            || id == "view status" || id == "transport status"
            || id == "audio show" || id == "timeline list" || id == "recipe save"
            || id == "motion show" || id == "fx list" {
            return true
        }
        return false
    }

    /// Bridges commands that accept a `workspace: String?` file path (such as `unify *`, `composite *`,
    /// `stream status`, `record attach`) by hydrating the project into an ephemeral temp workspace file.
    private static func runWithTempWorkspace<T>(
        projectPath: String,
        commandID: String,
        mutating: Bool,
        _ body: (String, ProjectManifest) async throws -> T
    ) async throws -> T {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-project-bridge-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempWorkspace = tempDir.appending(path: "workspace.json")

        if !mutating {
            let (state, manifest) = try await withLockedProject(
                at: projectPath, exclusive: false, lastSavedIfOpen: true
            ) { opened in
                try validateCommandKind(commandID, in: opened)
                return (try await hydrateWorkspaceState(from: opened).state, opened.manifest)
            }
            try WorkspaceLock(tempWorkspace.path).save(state)
            return try await body(tempWorkspace.path, manifest)
        }

        return try await withLockedProject(at: projectPath, exclusive: true) { opened in
            try validateCommandKind(commandID, in: opened)
            let (before, snapshot, loadedHistory) = try await hydrateWorkspaceState(from: opened, includeHistory: true)
            try WorkspaceLock(tempWorkspace.path).save(before)
            let result = try await body(tempWorkspace.path, opened.manifest)
            let after = try WorkspaceLock.loadSnapshot(at: tempWorkspace)
            let didPersist = try await persistWorkspaceState(after, previous: before, previousSnapshot: snapshot, into: &opened)
            if didPersist {
                await persistProjectHistory(
                    updated: after,
                    previous: before,
                    loaded: loadedHistory,
                    forceDrop: false,
                    in: opened
                )
            }
            return result
        }
    }

    private static func saveLastExport(
        _ lastExport: QuickExportConfiguration,
        into opened: inout OpenedProjectPackage
    ) throws {
        var nextExport = opened.exportConfiguration
        // Another command may have finished a newer export in this project meanwhile.
        guard !QuickExportConfiguration.isOutdated(lastExport.requestedAt, by: nextExport.lastExport?.requestedAt) else { return }
        nextExport.lastExport = lastExport
        nextExport.mediaEdit.activePresetID = lastExport.preset
        if let def = ExportPresetCatalog.definition(for: lastExport.preset) {
            if def.supportedKinds.contains(.photo) {
                nextExport.mediaEdit.photoPresetID = lastExport.preset
            }
            if def.supportedKinds.contains(.video) {
                nextExport.mediaEdit.videoPresetID = lastExport.preset
            }
        }
        if nextExport != opened.exportConfiguration {
            try ProjectPackageStore.saveExportConfiguration(nextExport, in: opened.packageURL)
            opened.exportConfiguration = nextExport
        }
    }

    /// Runs synchronous `export run|quick|split|carousel|batch` and `automation run` against a project
    /// by staging jobs in an ephemeral temp workspace, waiting for `ExportQueue`, and persisting only
    /// the updated export configuration when files were written.
    private static func runSynchronousExportUnderProject(
        _ command: Invocation,
        projectPath: String,
        manifestFiles: [String]?
    ) async throws -> Any {
        let id = command.command.id
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-project-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempWorkspace = tempDir.appending(path: "workspace.json")

        let (before, projectID, canonicalProjectPath) = try await withLockedProject(at: projectPath, exclusive: false) { opened -> (WorkspaceState, UUID, String) in
            try validateCommandKind(id, arguments: command.arguments, in: opened)
            let state = try await hydrateWorkspaceState(from: opened).state
            return (state, opened.manifest.id, opened.packageURL.path)
        }

        let operation = WorkspaceOperation(
            command: command,
            state: before,
            manifestFiles: manifestFiles
        )
        let (output, update) = try await operation.run()
        var stateToQueue = update ?? before
        if let response = output as? [String: Any],
           let ids = (response["jobs"] as? [[String: Any]])?.compactMap({ $0["id"] as? String }),
           !ids.isEmpty {
            let queuedIDs = Set(ids)
            for index in stateToQueue.jobs.indices where queuedIDs.contains(stateToQueue.jobs[index].id) {
                stateToQueue.jobs[index].projectID = projectID
                stateToQueue.jobs[index].projectPath = canonicalProjectPath
            }
        }
        try WorkspaceLock(tempWorkspace.path).save(stateToQueue)

        if let response = output as? [String: Any],
           let ids = (response["jobs"] as? [[String: Any]])?.compactMap({ $0["id"] as? String }),
           !ids.isEmpty {
            try ExportQueue.kick(tempWorkspace.path)
            return try await LuttyCLI.completeQueuedExport(
                command: command,
                id: id,
                workspacePath: tempWorkspace.path,
                response: response,
                jobIDs: ids
            ) { writtenOutputs, latestState in
                guard !writtenOutputs.isEmpty,
                      let lastExport = latestState?.lastExport,
                      lastExport != before.lastExport else { return }
                try await withLockedProject(at: projectPath, exclusive: true) { opened in
                    try saveLastExport(lastExport, into: &opened)
                }
            }
        }

        return output
    }

    // MARK: - Model Conversions (LibrarySnapshot <-> WorkspaceState)

    static func decision(from edit: LibrarySnapshot.Edit) -> Decision {
        var decision = Decision(file: "")
        decision.input = edit.input
        decision.look = edit.look
        decision.lookLink = edit.lookLink
        decision.inputLut = edit.technical
        decision.strength = edit.strength
        decision.crop = edit.crop == FrameCrop.original.rawValue ? "original" : edit.crop
        if let rect = edit.rectangle {
            decision.rectangle = [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)]
        }
        decision.customCropRatio = edit.customCropRatio
        if let variants = edit.cropVariants, !variants.isEmpty {
            var converted: [String: [Double]] = [:]
            converted.reserveCapacity(variants.count)
            for (key, rect) in variants {
                converted[key] = [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)]
            }
            decision.cropVariants = converted
        }
        decision.geometry = edit.geometry
        decision.stabilisation = edit.stabilisation
        decision.clipMotion = edit.clipMotion
        decision.videoFX = edit.videoFX
        decision.auto = edit.auto
        decision.autoBias = edit.autoBias
        decision.shotMatch = edit.shotMatch
        decision.rendering = edit.rendering
        decision.picture = edit.picture
        decision.retouch = edit.retouch
        decision.retouchOperations = edit.retouchOperations
        decision.styleLayers = edit.styleLayers
        decision.textOverlays = edit.textOverlays
        decision.timeline = edit.timeline
        decision.shotGrades = edit.shotGrades
        decision.audio = edit.audio
        decision.pictureReplacements = edit.pictureReplacements
        decision.reelCover = edit.reelCover
        return decision
    }

    static func libraryEdit(
        from decision: Decision,
        preserving existing: LibrarySnapshot.Edit?
    ) -> LibrarySnapshot.Edit {
        let rectangle: CGRect?
        if let values = decision.rectangle, values.count == 4 {
            rectangle = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        } else {
            rectangle = nil
        }

        let cropVariants: [String: CGRect]?
        if let rawVariants = decision.cropVariants, !rawVariants.isEmpty {
            var converted: [String: CGRect] = [:]
            converted.reserveCapacity(rawVariants.count)
            for (key, values) in rawVariants where values.count == 4 {
                converted[key] = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            }
            cropVariants = converted.isEmpty ? nil : converted
        } else {
            cropVariants = nil
        }

        let storedCrop = decision.crop == "original" ? FrameCrop.original.rawValue : decision.crop
        return LibrarySnapshot.Edit(
            bookmark: existing?.bookmark,
            input: decision.input,
            look: decision.look,
            lookLink: decision.lookLink,
            technical: decision.inputLut,
            strength: decision.strength,
            crop: storedCrop,
            rectangle: rectangle,
            customCropRatio: decision.customCropRatio,
            cropVariants: cropVariants,
            geometry: decision.geometry,
            auto: decision.auto,
            autoBias: decision.autoBias,
            shotMatch: decision.shotMatch,
            picture: decision.picture,
            retouch: decision.retouch,
            retouchOperations: decision.retouchOperations,
            styleLayers: decision.styleLayers,
            textOverlays: decision.textOverlays,
            timeline: decision.timeline,
            shotGrades: decision.shotGrades,
            audio: decision.audio,
            rendering: decision.rendering,
            stabilisation: decision.stabilisation,
            clipMotion: decision.clipMotion,
            videoFX: decision.videoFX,
            pictureReplacements: decision.pictureReplacements,
            reelCover: decision.reelCover,
            unknownFields: existing?.unknownFields ?? [:]
        )
    }

    private static func defaults(from settings: LibrarySnapshot.FolderSettings) -> AdditionalCommands.Defaults {
        AdditionalCommands.Defaults(
            input: settings.input,
            auto: settings.auto,
            enhance: settings.enhance,
            analyzeOnOpen: settings.analyzeOnOpen
        )
    }

    private static func folderSettings(
        from defaults: AdditionalCommands.Defaults,
        preserving existing: LibrarySnapshot.FolderSettings?
    ) -> LibrarySnapshot.FolderSettings {
        LibrarySnapshot.FolderSettings(
            input: defaults.input,
            auto: defaults.auto,
            enhance: defaults.enhance,
            analyzeOnOpen: defaults.analyzeOnOpen,
            unknownFields: existing?.unknownFields ?? [:]
        )
    }
}
