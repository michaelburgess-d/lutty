import CoreGraphics
import Darwin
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
        "composite regions detect", "composite regions list",
    ]

    static let workspaceOnlyExportCommands: Set<String> = [
        "export wait",
        "export cancel",
        "export retry",
        "export queue",
    ]

    /// Enforces per-kind project guardrails identically to the app, throwing `E_PROJECT_KIND_MISMATCH`
    /// when a command targets a deliverable domain that does not belong to `manifest.kind`.
    static func validateCommandKind(_ commandID: String, for manifest: ProjectManifest) throws {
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
    /// Set when a project edit succeeded but updating `cli-history.json` failed and the command result is not a dictionary.
    @MainActor static var historyWriteWarning: String?

    static let historyFileName = "cli-history.json"
    static let maximumHistoryBytes = 4 * 1024 * 1024

    private struct StoredProjectHistory: Codable {
        static let currentSchemaVersion = 1

        let schemaVersion: Int
        let history: WorkspaceHistory
    }

    private enum LoadedProjectHistory {
        case absent
        case loaded(WorkspaceHistory, encoded: Data)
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
        let hydrated = try await hydrateWorkspaceStateWithHistory(from: opened)
        return (hydrated.state, hydrated.snapshot)
    }

    private static func hydrateWorkspaceStateWithHistory(
        from opened: OpenedProjectPackage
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

        if !snapshot.styles.isEmpty {
            ProjectStyles.importStyles(snapshot.styles.map(LibraryPathKey.normalizedFilePath), into: &state)
        }

        state.compositeProject = opened.compositeProject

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
                var indexedOverlays: [(Int, String)] = []
                for (slotKey, ref) in record.attachments.sorted(by: { $0.key < $1.key }) {
                    let resolved = ProjectPathResolver.resolve(
                        mediaRef: ref,
                        packageURL: opened.packageURL,
                        checkSymlinkEscape: true
                    )
                    let path = LibraryPathKey.normalizedFilePath(resolved.resolvedURL?.path ?? ref.absolutePath)
                    switch slotKey {
                    case "background": attachments.background = path
                    case "content1": attachments.content1 = path
                    case "content2": attachments.content2 = path
                    default:
                        if slotKey.hasPrefix("overlay:") {
                            let index = Int(slotKey.dropFirst("overlay:".count)) ?? Int.max
                            indexedOverlays.append((index, path))
                        }
                    }
                }
                attachments.overlays = indexedOverlays.sorted { $0.0 < $1.0 }.map(\.1)
                state.recordAttachments = attachments
            }
        }

        let loadedHistory = loadProjectHistory(from: opened.packageURL, listedFiles: Set(state.files))
        if case .loaded(let history, _) = loadedHistory {
            state.history = history
        }

        return (state, snapshot, loadedHistory)
    }

    // MARK: - Persistence (WorkspaceState -> OpenedProjectPackage)

    static func persistWorkspaceState(
        _ updated: WorkspaceState,
        previous: WorkspaceState,
        previousSnapshot: LibrarySnapshot,
        into opened: inout OpenedProjectPackage
    ) async throws {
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
        if let recent = updated.recentFolders, recent != previousSnapshot.recentFolders {
            batch.recentFolders = recent
        }
        if updated.view.page != previousSnapshot.page {
            batch.page = .some(Optional(updated.view.page))
        }

        if !batch.isEmpty {
            try await opened.libraryStore.saveMutations(batch)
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
        }

        // 4. Persist composite.json when updated.
        if updated.compositeProject != opened.compositeProject, let composite = updated.compositeProject {
            try ProjectPackageStore.saveCompositeProject(composite, in: opened.packageURL)
            opened.compositeProject = composite
        }

        // 5. Persist export.json when lastExport changed.
        if updated.lastExport != previous.lastExport, let lastExport = updated.lastExport {
            var nextExport = opened.exportConfiguration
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

        // 6. Persist record.json when stream or record attachments changed.
        if updated.stream != previous.stream || updated.recordAttachments != previous.recordAttachments {
            var nextRecord = opened.recordState ?? ProjectRecordState()
            if let stream = updated.stream {
                nextRecord.streamDisplayPreset = stream.preset
                nextRecord.streamRecordToo = stream.recordToo
            }
            if updated.recordAttachments != previous.recordAttachments {
                var refs: [String: ProjectMediaRef] = [:]
                if let attachments = updated.recordAttachments {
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
                }
                nextRecord.attachments = refs
            }
            try ProjectPackageStore.saveRecordState(nextRecord, in: opened.packageURL)
            opened.recordState = nextRecord
        }
    }

    // MARK: - Persisted CLI History Journal

    private static func loadProjectHistory(
        from packageURL: URL,
        listedFiles: Set<String>
    ) -> LoadedProjectHistory {
        let fileURL = packageURL.standardizedFileURL.appending(path: historyFileName)
        let fd = fileURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        }
        if fd < 0 {
            return errno == ENOENT ? .absent : .dropped
        }
        defer { _ = Darwin.close(fd) }

        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= maximumHistoryBytes else {
            return .dropped
        }

        var data = Data()
        if info.st_size > 0 {
            data.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= maximumHistoryBytes {
            let requested = min(maximumHistoryBytes + 1 - data.count, buffer.count)
            let count = Darwin.read(fd, &buffer, requested)
            if count == 0 {
                break
            }
            if count < 0 {
                if errno == EINTR { continue }
                return .dropped
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard data.count <= maximumHistoryBytes,
              let stored = try? JSONDecoder().decode(StoredProjectHistory.self, from: data),
              stored.schemaVersion == StoredProjectHistory.currentSchemaVersion,
              stored.history.isValidForProject(listedFiles: listedFiles),
              let canonical = try? encodeProjectHistory(stored.history) else {
            return .dropped
        }
        return .loaded(stored.history, encoded: canonical)
    }

    private static func encodeProjectHistory(_ history: WorkspaceHistory) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(
            StoredProjectHistory(schemaVersion: StoredProjectHistory.currentSchemaVersion, history: history)
        )
        data.append(0x0A)
        guard data.count <= maximumHistoryBytes else {
            throw ProjectError.ioFailed("CLI history exceeds the 4 MiB limit.")
        }
        return data
    }

    private static func validateNotSymlinkRegularFile(at url: URL) throws -> Bool {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc != 0 {
            let code = errno
            if code == ENOENT { return false }
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not inspect '\(url.lastPathComponent)': \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw ProjectError.symlinkRejected(url.path)
        }
        guard fileType == S_IFREG else {
            throw ProjectError.ioFailed("'\(url.lastPathComponent)' is not a regular file.")
        }
        return true
    }

    private static func writeProjectHistory(_ data: Data, in packageURL: URL) throws {
        let directory = packageURL.standardizedFileURL
        let destination = directory.appending(path: historyFileName)
        _ = try validateNotSymlinkRegularFile(at: destination)

        let tempURL = directory.appending(path: ".lutty-\(historyFileName)-\(UUID().uuidString).tmp")
        let fd = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not create temporary file for '\(historyFileName)': \(reason).")
        }

        var closed = false
        var published = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !published {
                _ = tempURL.withUnsafeFileSystemRepresentation { path in
                    path.map { Darwin.unlink($0) } ?? 0
                }
            }
        }

        if Darwin.fchmod(fd, mode_t(0o600)) != 0 {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not set permissions on '\(historyFileName)': \(reason).")
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    let reason = String(cString: strerror(code))
                    throw ProjectError.ioFailed("Could not write '\(historyFileName)': \(reason).")
                }
                written += count
            }
        }

        if Darwin.fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                let reason = String(cString: strerror(code))
                throw ProjectError.ioFailed("Could not flush '\(historyFileName)': \(reason).")
            }
        }

        if Darwin.close(fd) != 0 {
            closed = true
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not close '\(historyFileName)': \(reason).")
        }
        closed = true

        _ = try validateNotSymlinkRegularFile(at: destination)
        let renamed = tempURL.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
                guard let src, let dst else { errno = EINVAL; return -1 }
                return Darwin.rename(src, dst)
            }
        }
        guard renamed == 0 else {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not publish '\(historyFileName)': \(reason).")
        }
        published = true
    }

    private static func removeProjectHistory(in packageURL: URL) throws {
        let destination = packageURL.standardizedFileURL.appending(path: historyFileName)
        guard try validateNotSymlinkRegularFile(at: destination) else { return }
        let rc = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.unlink(path)
        }
        if rc != 0, errno != ENOENT {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not remove '\(historyFileName)': \(reason).")
        }
    }

    /// Saves or removes `cli-history.json` under the caller's exclusive lock.
    /// Returns a warning if the journal alone could not be written, without losing the already-saved edit.
    private static func persistProjectHistory(
        updated: WorkspaceState,
        loaded: LoadedProjectHistory,
        in packageURL: URL
    ) -> String? {
        let prepared = updated.history?.preparedForProject(listedFiles: Set(updated.files))
        do {
            if let prepared {
                let encoded = try encodeProjectHistory(prepared)
                if case .loaded(_, let previousEncoded) = loaded, previousEncoded == encoded {
                    return nil
                }
                try writeProjectHistory(encoded, in: packageURL)
            } else {
                switch loaded {
                case .absent:
                    return nil
                case .loaded, .dropped:
                    try removeProjectHistory(in: packageURL)
                }
            }
            return nil
        } catch {
            return "The edit was saved, but CLI undo history could not be written: \(error.localizedDescription)"
        }
    }

    private static func attachingHistoryWarning(_ warning: String?, to output: Any) async -> Any {
        guard let warning else { return output }
        if var dict = output as? [String: Any] {
            var warnings = (dict["warnings"] as? [String]) ?? []
            warnings.append(warning)
            dict["warnings"] = warnings
            return dict
        }
        await MainActor.run { historyWriteWarning = warning }
        return output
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
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: false) { tempPath in
                try await UnifyCommands.run(command, workspace: tempPath)
            }
        }
        if id.hasPrefix("composite ") {
            if id == "composite layouts" || id == "composite layout style list" {
                return try await CompositeCommands.run(command, workspace: nil)
            }
            let mutating = !readOnlyCompositeCommands.contains(id)
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: mutating) { tempPath in
                try await CompositeCommands.run(command, workspace: tempPath)
            }
        }
        if id.hasPrefix("stream ") {
            if id == "stream sizes" || id == "stream help" {
                return try StreamCommands.run(command, workspace: nil)
            }
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: false) { tempPath in
                try StreamCommands.run(command, workspace: tempPath)
            }
        }
        if id.hasPrefix("record ") {
            if id == "record attach" {
                return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: true) { tempPath in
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
            return try await runWithTempWorkspace(projectPath: projectPath, commandID: id, mutating: mutating) { tempPath in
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
            return try await withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
                try validateCommandKind(id, for: opened.manifest)
                let (state, _) = try await hydrateWorkspaceState(from: opened)
                return try await WorkspaceOperation(
                    command: command,
                    state: state,
                    manifestFiles: manifest,
                    mediaFingerprints: mediaFingerprints(in: opened)
                ).run().0
            }
        }

        // Warm caches under a shared snapshot before acquiring the exclusive lock.
        var shotMatchWarm: ShotMatchCacheWarmResult?
        if id == "media cull auto-pick" || id == "media cull reject-flagged"
            || (id == "media versions" && !MediaVersionsCommands.isReadOnly(command))
            || (id == "media moments keep-only" && command["dry-run"] == nil)
            || (id == "grade match apply" && command["dry-run"] == nil && command["no-cache"] == nil) {
            let warmState = try await withLockedProject(at: projectPath, exclusive: false) { opened -> WorkspaceState in
                try validateCommandKind(id, for: opened.manifest)
                return try await hydrateWorkspaceState(from: opened).state
            }
            if id == "media cull auto-pick" || id == "media cull reject-flagged" {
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
            try validateCommandKind(id, for: opened.manifest)
            let (state, snapshot, loadedHistory) = try await hydrateWorkspaceStateWithHistory(from: opened)
            let operation = WorkspaceOperation(
                command: command,
                state: state,
                manifestFiles: manifest,
                shotMatchWarm: shotMatchWarm,
                mediaFingerprints: mediaFingerprints(in: opened)
            )
            let (output, update) = try await operation.run()
            if var update {
                if !id.hasPrefix("history "), command["dry-run"] == nil {
                    // `edits.sqlite` does not store `autoBiasBaseline`, so keep recorded Auto deltas aligned with what reloads.
                    for key in update.decisions.keys {
                        update.decisions[key]?.autoBiasBaseline = nil
                    }
                    try WorkspaceHistory.recording(command: command, output: output, before: state, after: &update)
                }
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
                }
                try await persistWorkspaceState(
                    update, previous: before.state, previousSnapshot: before.snapshot, into: &opened)
                let historyWarning: String? = command["dry-run"] == nil
                    ? persistProjectHistory(updated: update, loaded: loadedHistory, in: opened.packageURL)
                    : nil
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
                return await attachingHistoryWarning(historyWarning, to: output)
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
        let batchExport = id == "export batch" || id == "automation run"
        if id == "automation dry-run" || ((id == "export carousel" || id == "export run") && command["dry-run"] != nil) {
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
    private static func runWithTempWorkspace(
        projectPath: String,
        commandID: String,
        mutating: Bool,
        _ body: (String) async throws -> Any
    ) async throws -> Any {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-project-bridge-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempWorkspace = tempDir.appending(path: "workspace.json")

        if !mutating {
            let state: WorkspaceState = try await withLockedProject(
                at: projectPath, exclusive: false, lastSavedIfOpen: true
            ) { opened in
                try validateCommandKind(commandID, for: opened.manifest)
                return try await hydrateWorkspaceState(from: opened).state
            }
            try WorkspaceLock(tempWorkspace.path).save(state)
            return try await body(tempWorkspace.path)
        }

        return try await withLockedProject(at: projectPath, exclusive: true) { opened in
            try validateCommandKind(commandID, for: opened.manifest)
            let (before, snapshot, loadedHistory) = try await hydrateWorkspaceStateWithHistory(from: opened)
            try WorkspaceLock(tempWorkspace.path).save(before)
            let result = try await body(tempWorkspace.path)
            let after = try WorkspaceLock.loadSnapshot(at: tempWorkspace)
            try await persistWorkspaceState(after, previous: before, previousSnapshot: snapshot, into: &opened)
            let historyWarning = persistProjectHistory(updated: after, loaded: loadedHistory, in: opened.packageURL)
            return await attachingHistoryWarning(historyWarning, to: result)
        }
    }

    /// Runs synchronous `export run|quick|split|carousel|batch` and `automation run` against a project
    /// by staging jobs in an ephemeral temp workspace, waiting for `ExportQueue`, and persisting updates.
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

        let (before, snapshot) = try await withLockedProject(at: projectPath, exclusive: false) { opened -> (WorkspaceState, LibrarySnapshot) in
            try validateCommandKind(id, for: opened.manifest)
            return try await hydrateWorkspaceState(from: opened)
        }

        let operation = WorkspaceOperation(
            command: command,
            state: before,
            manifestFiles: manifestFiles
        )
        let (output, update) = try await operation.run()
        var stateToQueue = update ?? before
        let pendingLastExport: QuickExportConfiguration?
        if stateToQueue.lastExport != before.lastExport {
            pendingLastExport = stateToQueue.lastExport
            stateToQueue.lastExport = before.lastExport
        } else {
            pendingLastExport = nil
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
            ) { writtenOutputs in
                guard update != nil, var after = try? WorkspaceLock.loadSnapshot(at: tempWorkspace) else { return }
                if !writtenOutputs.isEmpty, let pendingLastExport {
                    after.lastExport = pendingLastExport
                }
                try await withLockedProject(at: projectPath, exclusive: true) { opened in
                    try await persistWorkspaceState(after, previous: before, previousSnapshot: snapshot, into: &opened)
                }
            }
        }

        if let after = try? WorkspaceLock.loadSnapshot(at: tempWorkspace), update != nil {
            try await withLockedProject(at: projectPath, exclusive: true) { opened in
                try await persistWorkspaceState(after, previous: before, previousSnapshot: snapshot, into: &opened)
            }
        }
        return output
    }

    // MARK: - Model Conversions (LibrarySnapshot <-> WorkspaceState)

    static func decision(from edit: LibrarySnapshot.Edit) -> Decision {
        var decision = Decision(file: "")
        decision.input = edit.input
        decision.look = edit.look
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
