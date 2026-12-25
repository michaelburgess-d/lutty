import AppKit
import CoreGraphics
import Foundation
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttyProject
import LuttySemantic

/// Owns the open project's collections, selection, live gesture edits, rendering and export.
/// Saved inside the project as `collections.json`, with undo history shared with the CLI.
@MainActor
final class CollectionsController: ObservableObject {
    enum ViewMode: String, CaseIterable, Identifiable, Sendable {
        case grid = "Grid"
        case large = "Large"
        case proof = "Proof"

        var id: Self { self }
        var title: String { rawValue }
        var symbol: String {
            switch self {
            case .grid: "square.grid.2x2"
            case .large: "rectangle"
            case .proof: "doc.text"
            }
        }
        var detail: String {
            switch self {
            case .grid: "Show all pictures in this collection as a grid."
            case .large: "Show the chosen picture large."
            case .proof: "Preview each PDF proof page as it will be saved."
            }
        }
    }

    enum Direction: Sendable {
        case left, right, up, down
    }

    enum NameSheet: Identifiable, Equatable {
        case create(pendingMedia: [URL]? = nil, pendingFindFrames: Bool = false)
        case rename(UUID, currentName: String)

        var id: String {
            switch self {
            case .create(let urls, let findFrames):
                "create-\(urls?.count ?? 0)-\(findFrames)"
            case .rename(let id, _):
                "rename-\(id.uuidString)"
            }
        }
    }

    enum PageStyleSheet: Identifiable, Equatable {
        case save(initialName: String)
        case rename(currentName: String)
        case remove(SavedCollectionPageStyle)
        case replaceMissingFonts(
            saved: SavedCollectionPageStyle,
            missingCreditFont: String?,
            missingSubtitleFont: String?
        )

        var id: String {
            switch self {
            case .save(let initialName):
                "save-\(initialName)"
            case .rename(let currentName):
                "rename-\(currentName)"
            case .remove(let saved):
                "remove-\(saved.name)"
            case .replaceMissingFonts(let saved, let credit, let subtitle):
                "fonts-\(saved.name)-\(credit ?? "")-\(subtitle ?? "")"
            }
        }
    }

    struct ExportCompletion: Equatable {
        let directory: URL
        let pictureCount: Int
        let omittedCount: Int
        /// The PDF, when a proof was saved instead of pictures.
        var proof: URL?
        /// 1-based page numbers of a proof printed at fewer than 150 pixels per inch.
        var lowResolutionPages: [Int] = []
        /// Per-picture breakdown of low-resolution slots in a proof.
        var lowResolutionPictures: [CollectionProofResult.LowResolutionDetail] = []
    }

    enum Output: String, CaseIterable, Sendable {
        case pictures = "Pictures"
        case proof = "PDF Proof"
    }

    struct LookKey: Hashable, Sendable {
        let style: String
        let strengthBits: UInt64
        let lut: URL?
        let fingerprint: String?

        init(_ look: FrameLook) {
            style = look.style
            strengthBits = look.strength.bitPattern
            lut = look.lut
            fingerprint = look.fingerprint
        }
    }

    struct ThumbKey: Hashable {
        let placementID: UUID
        let path: String
        let revision: CollectionRevision
        let frame: CollectionFrame?
        let showsEdits: Bool
        let sourceLook: LookKey?
        let collectionLook: LookKey?
        let editsRevision: Int
    }

    struct SourceKey: Hashable {
        let id: UUID
        let path: String
        let revision: CollectionRevision
    }

    /// Why a picture could not be drawn, and exactly what it was when that happened.
    struct RenderFailure {
        let key: ThumbKey
        let reason: String
    }

    weak var workspace: Workspace?

    // MARK: - Stored & Live State

    @Published private(set) var store = ProjectCollections()
    private(set) var hasStoredCollections = false

    @Published var isOpen = false
    @Published var selectedCollectionID: UUID?
    @Published var selectedPlacementIDs: Set<UUID> = []
    @Published var currentPlacementID: UUID?
    var selectionAnchorID: UUID?
    @Published var viewMode: ViewMode = .grid

    /// Set when the person clicks "Add From Media" so a return pill appears in Media's top strip.
    @Published var returnCollectionID: UUID?
    @Published var nameSheet: NameSheet?
    @Published var pageStyleSheet: PageStyleSheet?
    @Published var savedPageStyles: [SavedCollectionPageStyle] = []
    @Published var pageStylesLoadError: String?

    /// Source availability checked off the main thread (`ready`, `missing`, `changed`).
    @Published var sourceStates: [UUID: CollectionSourceState] = [:]
    /// Pictures that could not be drawn, such as a frame cut out of an edited video. Not tried again until they change.
    @Published var renderFailures: [UUID: RenderFailure] = [:]
    var checkedSources: Set<SourceKey> = []
    /// Original frame before stepping with `,` / `.`, cleared when selection or collection changes.
    @Published var steppedOrigins: [UUID: CollectionFrame] = [:]

    // MARK: - Export State

    @Published var output: Output = .pictures {
        didSet {
            guard oldValue != output else { return }
            handleOutputChanged()
        }
    }
    var activePageStyle: CollectionPageStyle {
        activeCollection?.pageStyle ?? CollectionPageStyle()
    }
    var proof: CollectionProofOptions {
        CollectionProofOptions(pageStyle: activePageStyle)
    }
    @Published var proofFacingPages = false {
        didSet {
            guard oldValue != proofFacingPages else { return }
            if viewMode == .proof { refreshProofPreview() }
        }
    }
    var lastContactSheetColumns = CollectionPageLayout.defaultContactSheetColumns
    @Published var format: FrameOutputFormat = .png
    @Published var destinationDirectory: URL?
    @Published var includeContactSheet = true
    @Published var exporting = false
    @Published var exportedCount = 0
    @Published var exportTotal = 0
    @Published var exportError: String?
    @Published var lastExportCompletion: ExportCompletion?

    // MARK: - Live Gesture State (Single Undo Step)

    /// Working copy during a slider drag or held Option-arrow reorder; committed on release as one undo step.
    @Published var liveCollection: MediaCollection?
    var liveEditLabel: String?
    /// The picture whose focal point is being moved. Each picture gets its own undo step.
    var liveFocalPlacementID: UUID?
    var reorderCommitTask: Task<Void, Never>?

    // MARK: - Search State (Transient — never saved or logged)

    @Published var searchQuery = ""
    @Published var searchPhase: CollectionSearchPhase = .idle
    /// Subtitle matches to show while the pictures are still being read.
    @Published var searchSoFar: CollectionSearchResult?
    @Published var wantsSearchFocus = false
    @Published var addingSearchMatchIDs: Set<Int> = []
    var searchGeneration = 0
    var searchedSourceKeys: [CollectionSearchSourceKey] = []
    var searchTask: Task<Void, Never>?
    var searchThumbTasks: [ThumbKey: Task<Void, Never>] = [:]
    var failedSearchThumbKeys: Set<ThumbKey> = []
    var visibleSearchItems: [Int: CollectionSearchMatchItem] = [:]
    var cachedSearchModel: SemanticModel?
    var hasResolvedSearchModel = false
    let searchTimelineCache = CollectionSearchTimelineCache()

    // MARK: - Render & Cache State

    @Published var thumbRevision = 0
    @Published var proofRevision = 0
    @Published var loadingPlacementIDs: Set<UUID> = []
    @Published var largeImage: CGImage?
    @Published var largeLoading = false
    @Published var largeError: String?
    var largePlacementID: UUID?
    var largeNeedsRedraw = false
    var gridColumns = 4

    var recentCollectionIDs: [UUID] = []
    var editsRevision = 0
    var thumbCache: [ThumbKey: CGImage] = [:]
    var thumbOrder: [ThumbKey] = []
    var lastKnownThumbs: [UUID: CGImage] = [:]
    var visiblePlacementIDs: Set<UUID> = []
    var thumbTasks: [UUID: Task<Void, Never>] = [:]
    var proofPageCache: [CollectionsProofPageKey: CollectionProofPreviewPage] = [:]
    var proofPageOrder: [CollectionsProofPageKey] = []
    /// The last page drawn for each visible page's slot set, kept up while the next one is drawn.
    var shownProofPages: [[UUID]: (key: CollectionsProofPageKey, page: CollectionProofPreviewPage)] = [:]
    var proofPageResolutions: [CollectionsProofPageKey: [CollectionProofPreviewPage.SlotResolution]] = [:]
    var proofPageErrors: [CollectionsProofPageKey: String] = [:]
    /// Which picture stopped a page from being made.
    var proofPageFailedPictures: [CollectionsProofPageKey: UUID] = [:]
    var proofTasks: [CollectionsProofPageKey: Task<Void, Never>] = [:]
    var largeTask: Task<Void, Never>?
    var stateRefreshTask: Task<Void, Never>?
    var exportTask: Task<Void, Never>?
    var addTask: Task<Void, Never>?
    var stepTask: Task<Void, Never>?
    /// Frames still to step while one step is being found, so holding the key loses none.
    var queuedSteps = 0
    /// Changes with the open project, so work begun in one never lands in another.
    var projectGeneration = 0

    var _renderer: CollectionRenderer?
    var renderer: CollectionRenderer {
        if let _renderer { return _renderer }
        let created = CollectionRenderer { [weak self] url in
            await MainActor.run { self?.preparedGrade(for: url) }
        }
        _renderer = created
        return created
    }

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    // MARK: - Derived Collections

    var availableViewModes: [ViewMode] {
        output == .proof ? [.grid, .large, .proof] : [.grid, .large]
    }

    var collections: [MediaCollection] { store.items }

    /// Collections ordered most recently used first, for Add to Collection menus.
    var recentCollections: [MediaCollection] {
        let byID = Dictionary(uniqueKeysWithValues: store.items.map { ($0.id, $0) })
        var ordered: [MediaCollection] = []
        var seen: Set<UUID> = []
        for id in recentCollectionIDs {
            if let item = byID[id], seen.insert(id).inserted { ordered.append(item) }
        }
        for item in store.items where seen.insert(item.id).inserted {
            ordered.append(item)
        }
        return ordered
    }

    var activeCollection: MediaCollection? {
        guard let id = selectedCollectionID else { return nil }
        if let liveCollection, liveCollection.id == id { return liveCollection }
        return store[id]
    }

    var activePlacements: [CollectionPlacement] { activeCollection?.placements ?? [] }

    var currentPlacement: CollectionPlacement? {
        guard let id = currentPlacementID else { return nil }
        return activePlacements.first { $0.id == id }
    }

    var selectedPlacements: [CollectionPlacement] {
        activePlacements.filter { selectedPlacementIDs.contains($0.id) }
    }

    /// What to save now, including a note being typed or a slider being dragged.
    var sidecarForSave: ProjectCollections? {
        guard hasStoredCollections || !store.items.isEmpty else { return nil }
        guard let liveCollection, let liveEditLabel else { return store }
        var saved = store
        try? saved.edit(liveCollection.id, liveEditLabel) { $0 = liveCollection }
        return saved
    }

    var usedFiles: [URL] { store.files }

    var canUndo: Bool { liveCollection != nil || store.undoLabel != nil }
    var canRedo: Bool { liveCollection == nil && store.redoLabel != nil }
    var undoTitle: String? { liveEditLabel ?? store.undoLabel }
    var redoTitle: String? { liveCollection == nil ? store.redoLabel : nil }

    var returnCollection: MediaCollection? {
        returnCollectionID.flatMap { store[$0] }
    }

    // MARK: - Project Lifecycle

    func loadFromProject(
        _ saved: ProjectCollections?,
        viewState: ProjectViewState,
        projectKind: ProjectKind
    ) {
        cancelAllTasks()
        discardLiveGesture()
        store = saved ?? ProjectCollections()
        hasStoredCollections = saved != nil
        recentCollectionIDs = store.items.map(\.id)
        sourceStates = [:]
        renderFailures = [:]
        steppedOrigins = [:]
        returnCollectionID = nil
        nameSheet = nil
        pageStyleSheet = nil
        exportError = nil
        lastExportCompletion = nil
        destinationDirectory = nil
        func choice<Choice: RawRepresentable>(_ key: String, _ standard: Choice) -> Choice where Choice.RawValue == String {
            guard case .string(let raw) = viewState.unknownFields[key] else { return standard }
            return Choice(rawValue: raw) ?? standard
        }
        output = choice("collectionsOutput", .pictures)
        format = choice("collectionsFormat", .png)
        includeContactSheet = viewState.unknownFields["collectionsContactSheet"] != .bool(false)
        viewMode = .grid
        proofFacingPages = false
        clearSearch()
        clearCaches()

        if case .string(let rawID) = viewState.unknownFields["selectedCollectionID"],
           let id = UUID(uuidString: rawID),
           store[id] != nil {
            selectedCollectionID = id
        } else {
            selectedCollectionID = store.items.first?.id
        }

        if case .string(let rawPicID) = viewState.unknownFields["selectedCollectionPictureID"],
           let picID = UUID(uuidString: rawPicID),
           activePlacements.contains(where: { $0.id == picID }) {
            currentPlacementID = picID
            selectedPlacementIDs = [picID]
            selectionAnchorID = picID
        } else {
            syncSelectionToActiveCollection()
        }
        if output == .proof, !activePlacements.isEmpty { viewMode = .proof }

        let savedOpen: Bool = if case .bool(let flag) = viewState.unknownFields["collectionsOpen"] { flag } else { false }
        let shouldOpen = [.mediaEdit, .reel].contains(projectKind)
            && viewState.lastPage == Page.media.automationName
            && savedOpen
        isOpen = shouldOpen
        refreshSavedPageStyles()
        if isOpen {
            refreshSourceStates()
            refreshLargeImage()
            refreshProofPreview()
        }
    }

    func saveViewState() {
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func persistViewState(into viewState: inout ProjectViewState) {
        // Only choices that differ from the usual ones are written.
        viewState.unknownFields["collectionsOutput"] = output == .pictures ? nil : .string(output.rawValue)
        viewState.unknownFields["collectionsFormat"] = format == .png ? nil : .string(format.rawValue)
        viewState.unknownFields["collectionsContactSheet"] = includeContactSheet ? nil : .bool(false)
        if isOpen {
            viewState.unknownFields["collectionsOpen"] = .bool(true)
        } else {
            viewState.unknownFields.removeValue(forKey: "collectionsOpen")
        }
        if let id = selectedCollectionID {
            viewState.unknownFields["selectedCollectionID"] = .string(id.uuidString)
        } else {
            viewState.unknownFields.removeValue(forKey: "selectedCollectionID")
        }
        if let picID = currentPlacementID {
            viewState.unknownFields["selectedCollectionPictureID"] = .string(picID.uuidString)
        } else {
            viewState.unknownFields.removeValue(forKey: "selectedCollectionPictureID")
        }
    }

    func resetForProjectSwitch() {
        cancelAllTasks()
        discardLiveGesture()
        store = ProjectCollections()
        hasStoredCollections = false
        isOpen = false
        selectedCollectionID = nil
        selectedPlacementIDs = []
        currentPlacementID = nil
        selectionAnchorID = nil
        viewMode = .grid
        proofFacingPages = false
        returnCollectionID = nil
        nameSheet = nil
        pageStyleSheet = nil
        sourceStates = [:]
        renderFailures = [:]
        steppedOrigins = [:]
        destinationDirectory = nil
        exportError = nil
        lastExportCompletion = nil
        recentCollectionIDs = []
        visiblePlacementIDs = []
        clearSearch()
        clearCaches()
        LayoutUndoNotices.shared.dismiss()
    }

    func relink(_ moves: ProjectPathRemap) {
        commitPendingGesture()
        guard let updated = try? moves.updated(store) else { return }
        store = updated
        hasStoredCollections = true
        clearCaches()
        handleCollectionChangedForSearch()
        refreshSourceStates()
        refreshLargeImage()
        refreshProofPreview()
        workspace?.scheduleProjectSidecarSave()
    }

    func fileEditsChanged() {
        editsRevision &+= 1
        renderFailures = [:]
        dropRenderer()
        cancelSearchThumbnails()
        failedSearchThumbKeys = []
        scheduleVisibleSearchThumbnails()
        scheduleVisibleThumbnails()
        refreshLargeImage()
        refreshProofPreview()
    }

    // MARK: - Navigation & Mode

    func open(collectionID: UUID? = nil) {
        guard let workspace, workspace.supportsCollections else { return }
        if workspace.frameFinderOpen { workspace.closeFrameFinder() }
        if workspace.cull.isCullMode { workspace.setCullMode(false) }
        // The player is not on this page, so nothing could stop it.
        if workspace.playing { workspace.stopTransport() }
        if workspace.previewFullscreen { workspace.leavePreviewFullscreen() }
        if let collectionID, store[collectionID] != nil {
            selectCollection(collectionID)
        } else if selectedCollectionID == nil {
            selectCollection(store.items.first?.id)
        }
        returnCollectionID = nil
        if workspace.page != .media { workspace.page = .media }
        if !isOpen {
            isOpen = true
            workspace.scheduleProjectSidecarSave(marksChange: false)
        }
        refreshSavedPageStyles()
        refreshSourceStates()
        scheduleVisibleThumbnails()
        refreshLargeImage()
        refreshProofPreview()
    }

    func close() {
        commitPendingGesture()
        guard isOpen else { return }
        isOpen = false
        viewMode = .grid
        clearSearch()
        clearLargeImage()
        cancelProofTasks()
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func goToMediaToAdd() {
        commitPendingGesture()
        returnCollectionID = selectedCollectionID
        isOpen = false
        if let workspace, workspace.page != .media {
            workspace.page = .media
        }
        // Add to Collection is in this section, which starts closed.
        workspace?.openInspectorSection("media.selection")
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func returnFromMedia() {
        let target = returnCollectionID ?? selectedCollectionID
        returnCollectionID = nil
        open(collectionID: target)
    }

    func dismissReturnButton() {
        returnCollectionID = nil
    }

    func selectCollection(_ id: UUID?) {
        commitPendingGesture()
        guard selectedCollectionID != id else { return }
        selectedCollectionID = id
        if let id { markRecent(id) }
        steppedOrigins = [:]
        forgetShownPictures()
        exportError = nil
        lastExportCompletion = nil
        // A folder chosen for one collection must not collect the pictures of the next.
        destinationDirectory = nil
        viewMode = output == .proof && !(id.flatMap { store[$0]?.placements.isEmpty } ?? true) ? .proof : .grid
        clearSearch()
        syncSelectionToActiveCollection()
        refreshSavedPageStyles()
        refreshSourceStates()
        scheduleVisibleThumbnails()
        refreshLargeImage()
        refreshProofPreview()
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func setViewMode(_ mode: ViewMode) {
        guard viewMode != mode else { return }
        if mode == .large, currentPlacementID == nil, let first = activePlacements.first?.id {
            currentPlacementID = first
            selectedPlacementIDs = [first]
            selectionAnchorID = first
        }
        // Results show in place of the grid, so a search can’t stay on behind another view.
        if mode != .grid { clearSearch() }
        viewMode = mode
        refreshLargeImage()
        refreshProofPreview()
    }

    func toggleLarge(placementID: UUID? = nil) {
        if let placementID, activePlacements.contains(where: { $0.id == placementID }) {
            currentPlacementID = placementID
            if !selectedPlacementIDs.contains(placementID) {
                selectedPlacementIDs = [placementID]
                selectionAnchorID = placementID
            }
        }
        guard !activePlacements.isEmpty else { return }
        let back: ViewMode = output == .proof ? .proof : .grid
        setViewMode(viewMode == .large ? back : .large)
    }

    // MARK: - Collection CRUD

    func suggestedNewName() -> String {
        var number = 1
        while store.named("Collection \(number)") != nil { number += 1 }
        return "Collection \(number)"
    }

    func promptNewCollection(pendingMedia: [URL]? = nil, pendingFindFrames: Bool = false) {
        commitPendingGesture()
        nameSheet = .create(pendingMedia: pendingMedia, pendingFindFrames: pendingFindFrames)
    }

    func promptRenameActiveCollection() {
        guard let collection = activeCollection else { return }
        commitPendingGesture()
        nameSheet = .rename(collection.id, currentName: collection.name)
    }

    func submitNameSheet(_ rawName: String) -> String? {
        guard let sheet = nameSheet else { return nil }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        switch sheet {
        case .create(let pendingMedia, let pendingFindFrames):
            do {
                let id = try mutate { try $0.create(trimmed) }
                nameSheet = nil
                selectCollection(id)
                if let pendingMedia, !pendingMedia.isEmpty {
                    addFromMedia(files: pendingMedia, to: id)
                } else if pendingFindFrames, let finder = workspace?.frameFinder {
                    addFromFindFrames(controller: finder, to: id)
                } else if !isOpen {
                    open(collectionID: id)
                }
                return nil
            } catch {
                return FailureText.plainReason(for: error)
            }
        case .rename(let id, _):
            do {
                try mutate { try $0.rename(id, to: trimmed) }
                nameSheet = nil
                return nil
            } catch {
                return FailureText.plainReason(for: error)
            }
        }
    }

    func duplicateActiveCollection() {
        guard let current = activeCollection else { return }
        let copyName = store.freeName("\(current.name) Copy")
        do {
            let newID = try mutate { try $0.duplicate(current.id, as: copyName) }
            selectCollection(newID)
            luttyAnnounce("Duplicated \(current.name) as \(copyName)")
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func deleteActiveCollection() {
        guard let current = activeCollection else { return }
        let deletedName = current.name
        let deletedID = current.id
        let previousIndex = store.items.firstIndex { $0.id == deletedID } ?? 0
        do {
            try mutate { try $0.delete(deletedID) }
            if returnCollectionID == deletedID { returnCollectionID = nil }
            let nextID = store.items.indices.contains(previousIndex)
                ? store.items[previousIndex].id
                : store.items.last?.id
            selectCollection(nextID)
            LayoutUndoNotices.shared.show("Deleted “\(deletedName)”", systemImage: "trash", onUndo: undoIfLatest())
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    // MARK: - Undo / Redo & Live Gestures

    @discardableResult
    func undo() -> String? {
        commitPendingGesture()
        guard let label = store.undo() else { return nil }
        hasStoredCollections = true
        afterStoreMutation()
        return label
    }

    /// Undo for a notice about the change just made. It does nothing once something else has changed since.
    func undoIfLatest() -> () -> Void {
        let made = store
        return { [weak self] in
            guard let self else { return }
            guard self.store == made, self.liveCollection == nil else {
                self.workspace?.reportWorkflowStatus("Your collections changed since then. Use Undo in Collections.")
                return
            }
            self.undo()
        }
    }

    @discardableResult
    func redo() -> String? {
        commitPendingGesture()
        guard let label = store.redo() else { return nil }
        hasStoredCollections = true
        afterStoreMutation()
        return label
    }

    func commitPendingGesture() {
        reorderCommitTask?.cancel()
        reorderCommitTask = nil
        guard let pending = liveCollection, let label = liveEditLabel else { return }
        liveCollection = nil
        liveEditLabel = nil
        guard let stored = store[pending.id], stored != pending else { return }
        do {
            try store.edit(pending.id, label) { $0 = pending }
            hasStoredCollections = true
            workspace?.scheduleProjectSidecarSave()
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func scheduleReorderCommit() {
        reorderCommitTask?.cancel()
        reorderCommitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.commitPendingGesture()
        }
    }

    func discardLiveGesture() {
        reorderCommitTask?.cancel()
        reorderCommitTask = nil
        liveCollection = nil
        liveEditLabel = nil
    }

    // MARK: - Helpers

    @discardableResult
    func mutate<Result>(_ change: (inout ProjectCollections) throws -> Result) rethrows -> Result {
        commitPendingGesture()
        let result = try change(&store)
        hasStoredCollections = true
        afterStoreMutation()
        return result
    }

    func afterStoreMutation() {
        if let id = selectedCollectionID, store[id] == nil {
            selectedCollectionID = store.items.first?.id
            forgetShownPictures()
        } else if selectedCollectionID == nil {
            selectedCollectionID = store.items.first?.id
        }
        syncSelectionToActiveCollection()
        handleCollectionChangedForSearch()
        refreshSourceStatesIfNeeded()
        scheduleVisibleThumbnails()
        if viewMode == .large { refreshLargeImage() }
        if viewMode == .proof { refreshProofPreview() }
        workspace?.scheduleProjectSidecarSave()
    }

    func syncSelectionToActiveCollection() {
        let ids = Set(activePlacements.map(\.id))
        selectedPlacementIDs = selectedPlacementIDs.intersection(ids)
        if let current = currentPlacementID, !ids.contains(current) {
            currentPlacementID = activePlacements.first { selectedPlacementIDs.contains($0.id) }?.id
                ?? activePlacements.first?.id
        }
        if currentPlacementID == nil, let first = activePlacements.first?.id, selectedPlacementIDs.isEmpty {
            currentPlacementID = first
            selectedPlacementIDs = [first]
        }
        if let anchor = selectionAnchorID, !ids.contains(anchor) {
            selectionAnchorID = currentPlacementID
        }
        if activePlacements.isEmpty {
            viewMode = .grid
        }
    }

    func markRecent(_ id: UUID) {
        recentCollectionIDs.removeAll { $0 == id }
        recentCollectionIDs.insert(id, at: 0)
    }

    func orderMediaFiles(_ files: [URL], in workspace: Workspace) -> [URL] {
        let wanted = Set(files.map(\.standardizedFileURL))
        var result: [URL] = []
        var seen: Set<URL> = []
        for url in workspace.shownMedia where wanted.contains(url.standardizedFileURL) {
            if seen.insert(url.standardizedFileURL).inserted { result.append(url) }
        }
        for url in workspace.pictures where wanted.contains(url.standardizedFileURL) {
            if seen.insert(url.standardizedFileURL).inserted { result.append(url) }
        }
        for url in files where seen.insert(url.standardizedFileURL).inserted {
            result.append(url)
        }
        return result
    }

    func preparedGrade(for url: URL) -> Grade? {
        guard let workspace else { return nil }
        var decision = workspace.resolvedGrade(for: url)
        let needsTokens = decision.textOverlays.contains { TextTokens.containsTokens($0.content) }
        if needsTokens, let cached = workspace.cachedTextTokenMetadata(for: url) {
            decision.textTokenContext = TextTokenContext(
                source: url,
                metadata: cached,
                savedPlaces: workspace.placeNames.savedNames,
                index: workspace.textTokenIndex(for: url)
            )
        }
        return decision
    }
}
