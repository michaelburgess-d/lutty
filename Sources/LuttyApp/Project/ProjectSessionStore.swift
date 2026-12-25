import Foundation
import LuttyCore
import Observation
import LuttyComposite
import LuttyProject

/// The one project currently mounted in this window (Plan 101.2).
///
/// Deliberately a plain value: the project-scoped `LibraryStore` and the `.project.lock` handle live on
/// `ProjectSessionStore`, so comparing or copying an `ActiveProject` never touches SQLite or a lock file.
struct ActiveProject: Equatable {
    var packageURL: URL
    var manifest: ProjectManifest
    var exportConfiguration: ProjectExportConfiguration
    var isScratch: Bool
    var hasUserMutations: Bool
    /// Another copy of Lutty has it open for editing. Nothing is written to it from here.
    var isReadOnly: Bool

    init(
        packageURL: URL,
        manifest: ProjectManifest,
        exportConfiguration: ProjectExportConfiguration,
        isScratch: Bool,
        hasUserMutations: Bool = false,
        isReadOnly: Bool = false
    ) {
        self.packageURL = packageURL.standardizedFileURL
        self.manifest = manifest
        self.exportConfiguration = exportConfiguration
        self.isScratch = isScratch
        self.hasUserMutations = hasUserMutations
        self.isReadOnly = isReadOnly
    }

    var id: UUID { manifest.id }
    var name: String { manifest.name }
    var kind: ProjectKind { manifest.kind }
    var tabPolicy: ProjectTabPolicy { manifest.tabPolicy }

    /// Trimmed project name, falling back to the kind's untitled name.
    var displayName: String {
        let trimmed = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? manifest.kind.untitledName : trimmed
    }

    /// Whether every view shows the two alike. They may differ in when they were saved, in the tab and the picture that
    /// open with the project, and in the bookmark of the same linked folder.
    func looksLike(_ other: ActiveProject) -> Bool {
        var same = self
        same.manifest.modifiedAt = other.manifest.modifiedAt
        same.manifest.viewState = other.manifest.viewState
        same.manifest.linkedFolder?.bookmarkData = other.manifest.linkedFolder?.bookmarkData
        return same == other
    }
}

/// What Undo needs to bring a deleted virtual copy back whole, across every per-file table.
struct DeletedVirtualCopy {
    var edit: LibrarySnapshot.Edit
    var mark: MediaMark?
    var moments: LibrarySnapshot.MomentRecord?
    var postNotes: PostNotes?
    var enhance: EnhanceRecord?
    var inheritedDefaults: LibrarySnapshot.FolderSettings?
    var cameraFacts: CameraFacts?
}

/// Per-window project session state (Plan 101.2): the active project, its project-scoped library store and
/// lock, Project Hub lists, and transient project banners.
///
/// Kept as an isolated `@MainActor @Observable` store (mirroring `LayoutStore` and `SearchFilterStore`) so
/// save banners, recents refreshes, and scratch-mutation flips never fire `Workspace.objectWillChange` and
/// re-render the media grid, storyboard, or Batch inspector.
@MainActor @Observable
final class ProjectSessionStore {
    var activeProject: ActiveProject? {
        get {
            access(keyPath: \.activeProject)
            return mountedProject
        }
        set { withMutation(keyPath: \.activeProject) { mountedProject = newValue } }
    }
    @ObservationIgnored private var mountedProject: ActiveProject?
    var activeLibraryStore: LibraryStore? = nil
    var lockHandle: ProjectPackageLockHandle? = nil
    var recentProjects: [ResolvedRecentProject] = []
    var drafts: [ProjectDraftSummary] = []
    var hubRefreshToken: UInt64 = 0
    var sharedItems: [ResolvedSharedItem] = []
    var sharedCopiesBytes: Int64 = 0
    var sharedScrollToken: UUID? = nil
    var recoverableScratchProjects: [ScratchProjectSummary] = []
    /// Hides the Hub's unsaved-projects banner until the next launch.
    var recoveryBannerDismissed = false
    var selectedHubKind: ProjectKind = .mediaEdit
    var showingProjectSettings: Bool = false
    var showingNewProjectSheet: Bool = false
    var isTransitioning: Bool = false
    /// Why nothing can be edited for a moment, or nil. Shown over the workspace.
    var editingPauseReason: String?
    var saveBanner: String? = nil
    /// The failure on the Project Hub or in Project Settings, and what failed, in the words given to `FailureText`.
    private(set) var errorMessage: String? = nil
    @ObservationIgnored private(set) var errorAction: String?

    @ObservationIgnored private var saveBannerTask: Task<Void, Never>?
    /// References made ahead of a save for files the manifest does not list yet, by normalised path.
    @ObservationIgnored private var preparedMediaRefs: (packageURL: URL, refs: [String: ProjectMediaRef])?
    /// Runs one project transition at a time. See `withProjectTransition` in `WorkspaceProject.swift`.
    @ObservationIgnored let transitions = ProjectTransitionGate()
    /// Changes when another project takes the workspace over. The project's own ID also changes when it is saved
    /// somewhere else, although the person goes on working in it.
    @ObservationIgnored var mountID = UUID()
    /// The `mountID` of a new project whose first files are being put in its Reel or Talk.
    @ObservationIgnored var startingMedia: UUID?
    /// Missing files relinked since this project opened. Opening a project takes a moment, so its Reel and Composite may
    /// only be read after one of them.
    @ObservationIgnored var relinks = ProjectPathRemap()
    /// What Undo and Redo need to put a relinked file back, by the path of the missing one.
    @ObservationIgnored var relinkedFiles: [String: RelinkedFile] = [:]
    /// What Undo needs to put back a virtual copy that was deleted.
    @ObservationIgnored var deletedVirtualCopies: [URL: DeletedVirtualCopy] = [:]
    /// What failed while this project was open, in the words given to `FailureText`. It is over once the project closes.
    @ObservationIgnored var failedActions: Set<String> = []
    /// Files the project lists that aren't in the Media Tray, so saving doesn't drop them.
    @ObservationIgnored var unresolvedMedia = UnresolvedProjectMedia()
    /// Every file the project's own documents used when it opened, so reading its folder keeps their edits.
    @ObservationIgnored var filesUsedOnOpening: [URL] = []
    @ObservationIgnored var isLoadingInitialMedia = false
    @ObservationIgnored private var initialMediaWaiters: [CheckedContinuation<Void, Never>] = []

    func finishInitialMediaLoad() {
        isLoadingInitialMedia = false
        let waiters = initialMediaWaiters
        initialMediaWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    func waitForInitialMediaLoad() async {
        guard isLoadingInitialMedia else { return }
        await withCheckedContinuation { continuation in
            if isLoadingInitialMedia {
                initialMediaWaiters.append(continuation)
            } else {
                continuation.resume()
            }
        }
    }

    func showError(_ message: String, doing: String? = nil) {
        errorMessage = message
        errorAction = doing
    }

    func clearError() {
        errorAction = nil
        if errorMessage != nil { errorMessage = nil }
    }

    /// Clears the error only when it is about `doing`.
    func clearError(doing: String) {
        if errorAction == doing { clearError() }
    }

    var activeTabPolicy: ProjectTabPolicy {
        activeProject?.tabPolicy ?? ProjectTabPolicy(kind: .mediaEdit)
    }

    var hasActiveProject: Bool { activeProject != nil }

    var hasUnsavedScratchProject: Bool {
        activeProject.map { $0.isScratch && $0.hasUserMutations && !$0.isReadOnly } ?? false
    }

    var windowTitle: String {
        activeProject?.displayName ?? "Lutty"
    }

    /// Native window subtitle: empty on the Project Hub, otherwise `ProjectKind.windowSubtitle`.
    var windowSubtitle: String {
        guard let project = activeProject else { return "" }
        return project.kind.windowSubtitle(
            projectName: project.displayName,
            neverSaved: project.isScratch,
            hasUserChanges: project.hasUserMutations,
            isReadOnly: project.isReadOnly)
    }

    var representedURL: URL? {
        activeProject.flatMap { $0.isScratch ? nil : $0.packageURL }
    }

    /// Takes what an autosave folded into the project. Most of the views read the project, and an autosave follows every
    /// mark, so they are only told when they would show something else. Project Settings also shows the size on disk,
    /// which changes with every save.
    func keepFolded(_ project: ActiveProject) {
        if !showingProjectSettings, let mountedProject, project.looksLike(mountedProject) {
            self.mountedProject = project
        } else {
            activeProject = project
        }
    }

    /// Records a user-visible change in the active project. Only the first mutation of a scratch project
    /// publishes a change; later edits leave observation (and the window subtitle) untouched.
    func markUserMutation() {
        guard var project = activeProject, !project.hasUserMutations else { return }
        project.hasUserMutations = true
        activeProject = project
    }

    /// Shows the brief `"Saved"` confirmation, clearing itself after a short delay.
    func showSaved() {
        saveBannerTask?.cancel()
        saveBanner = "Saved"
        saveBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.saveBanner == "Saved" else { return }
            self.saveBanner = nil
            self.saveBannerTask = nil
        }
    }

    /// Makes the references that saving `media` will need. Each new file needs a bookmark, which is slow, so this
    /// runs off the main thread. The result is kept even if the save is superseded, for the next one.
    func prepareMediaRefs(for media: [URL]) async {
        guard let project = activeProject else { return }
        let packageURL = project.packageURL
        let saved = project.manifest.mediaItems
        let prepared = preparedMediaRefs.flatMap { $0.packageURL == packageURL ? $0.refs : nil } ?? [:]
        let made = await Task.detached(priority: .userInitiated) { () -> [String: ProjectMediaRef] in
            var known = Set(saved.map { LibraryPathKey.normalizedFilePath($0.absolutePath) })
            known.formUnion(prepared.keys)
            var added: [(key: String, url: URL)] = []
            for url in media where !VirtualCopyKey.isCopy(url.path) {
                let standardized = url.standardizedFileURL
                let key = LibraryPathKey.normalizedFilePath(standardized.path)
                if known.insert(key).inserted { added.append((key, standardized)) }
            }
            let refs = ProjectPathResolver.makeMediaRefs(for: added.map(\.url), packageURL: packageURL)
            return Dictionary(uniqueKeysWithValues: zip(added.map(\.key), refs))
        }.value
        guard !made.isEmpty, activeProject?.packageURL == packageURL else { return }
        preparedMediaRefs = (packageURL, prepared.merging(made) { current, _ in current })
    }

    /// Hands over the prepared references for the active project and forgets them.
    func takePreparedMediaRefs() -> [String: ProjectMediaRef] {
        let prepared = preparedMediaRefs
        preparedMediaRefs = nil
        guard let prepared, prepared.packageURL == activeProject?.packageURL else { return [:] }
        return prepared.refs
    }

    /// Clears every mounted-project reference. Callers flush, checkpoint, and release the lock first.
    func clearActiveProject() {
        saveBannerTask?.cancel()
        saveBannerTask = nil
        saveBanner = nil
        lockHandle?.release()
        lockHandle = nil
        activeLibraryStore = nil
        unresolvedMedia = UnresolvedProjectMedia()
        filesUsedOnOpening = []
        mountID = UUID()
        relinks = ProjectPathRemap()
        relinkedFiles = [:]
        deletedVirtualCopies = [:]
        activeProject = nil
        preparedMediaRefs = nil
        finishInitialMediaLoad()
    }
}

/// Unsaved projects the person answered Don’t Save for while Lutty keeps a copy. They wait in the Project Hub, and
/// opening Lutty doesn't bring them back by itself. Restoring one takes it off the list.
@MainActor
enum DeclinedProjects {
    private static let key = "project.keptAfterDontSave"

    static var ids: Set<UUID> {
        Set((UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    static func insert(_ id: UUID) { write(ids.union([id])) }

    static func remove(_ id: UUID) { write(ids.subtracting([id])) }

    static func keep(only present: [UUID]) { write(ids.intersection(present)) }

    private static func write(_ next: Set<UUID>) {
        guard next != ids else { return }
        if next.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(next.map(\.uuidString).sorted(), forKey: key)
        }
    }
}

/// Undo for projects moved to the Trash, shown on the Project Hub.
@MainActor
enum ProjectUndoNotices {
    static let shared: UndoNoticeCenter = {
        let center = UndoNoticeCenter()
        center.lifetime = .seconds(12)
        return center
    }()
}
