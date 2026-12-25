import AppKit
import CoreGraphics
import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation
import LuttySemantic

/// Thumbnail LRU rendering, Large view rendering, source-state checks and export for `CollectionsController`.
@MainActor
extension CollectionsController {
    private static let thumbCacheLimit = 240
    private static let maxConcurrentThumbTasks = 4

    // MARK: - Problem / Preflight Queries

    func state(for placement: CollectionPlacement) -> CollectionSourceState {
        sourceStates[placement.sourceID] ?? .ready
    }

    func placementProblemBadge(_ placement: CollectionPlacement) -> String? {
        switch state(for: placement) {
        case .missing: return "Missing"
        case .changed: return "File changed"
        case .ready: break
        }
        return renderError(for: placement) == nil ? nil : "Can’t show"
    }

    /// Why this picture could not be drawn as it is now. A change to it clears the reason.
    func renderError(for placement: CollectionPlacement) -> String? {
        guard let failure = renderFailures[placement.id], let collection = activeCollection,
              failure.key == thumbKey(for: placement, in: collection) else { return nil }
        return failure.reason
    }

    var blockedPlacementIDs: Set<UUID> {
        guard let collection = activeCollection else { return [] }
        return Set(collection.placements.filter { placement in
            state(for: placement) != .ready || renderError(for: placement) != nil
        }.map(\.id))
    }

    var exportableCount: Int {
        max(0, activePlacements.count - blockedPlacementIDs.count)
    }

    var canExport: Bool {
        !exporting && activeCollection != nil && exportableCount > 0 && blockedProofPage == nil
    }

    var primaryExportTitle: String {
        guard let collection = activeCollection else { return "Export Collection" }
        let total = collection.placements.count
        let blocked = blockedPlacementIDs.count
        let ready = max(0, total - blocked)
        if total == 0 { return "Export Collection" }
        if ready == 0 { return "Export Collection" }
        if output == .proof {
            let pageCount = proofPlan(for: collection).pages.count
            guard pageCount > 0 else { return "Export Collection" }
            return pageCount == 1 ? "Save 1-Page Proof" : "Save \(pageCount)-Page Proof"
        }
        if blocked > 0 {
            return ready == 1 ? "Export 1 Ready Picture" : "Export \(ready) Ready Pictures"
        }
        return ready == 1 ? "Export 1 Picture" : "Export \(ready) Pictures"
    }

    var exportConsequence: String {
        var parts: [String]
        if output == .proof {
            parts = ["PDF", proof.page.title]
            if proof.page != .square { parts.append(proof.isPortrait ? "portrait" : "landscape") }
            switch proof.layout {
            case .single: break
            case .pair: parts.append("pair")
            case .contactSheet(let columns): parts.append("contact sheet (\(columns) columns)")
            }
            if proof.fills { parts.append("fill") }
            if proof.credited { parts.append("credits") }
        } else {
            parts = [format.title, "full size"] + (includeContactSheet ? ["contact sheet"] : [])
        }
        let folder = resolvedExportDirectory
        if let folder {
            parts.append("→ \(Self.shortPath(folder))")
        }
        return parts.joined(separator: " · ")
    }

    var resolvedExportDirectory: URL? {
        if let destinationDirectory { return destinationDirectory }
        guard let workspace, let collection = activeCollection else { return nil }
        let root: URL
        if let main = workspace.mainExportDestination {
            root = main
        } else if let firstSource = collection.sources.first?.url {
            root = workspace.defaultExportDirectory(for: firstSource, batch: false)
        } else if let projectURL = workspace.activeProject?.packageURL, !workspace.hasUnsavedScratchProject {
            root = projectURL.deletingLastPathComponent().appending(path: "Exports", directoryHint: .isDirectory)
        } else {
            root = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        }
        return root.appending(path: sanitizedFolderName(collection.name), directoryHint: .isDirectory)
    }

    // MARK: - Source States

    func refreshSourceStates() {
        stateRefreshTask?.cancel()
        guard let collection = activeCollection else {
            sourceStates = [:]
            checkedSources = []
            return
        }
        let sources = collection.sources
        let collectionID = collection.id
        checkedSources = Self.sourceKeys(collection)
        stateRefreshTask = Task { [weak self] in
            let states = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.state()) })
            }.value
            guard !Task.isCancelled, let self, self.activeCollection?.id == collectionID else { return }
            // A file that came back can be drawn again.
            let returned = Set(states.filter { $0.value == .ready && (self.sourceStates[$0.key] ?? .ready) != .ready }.keys)
            for placement in self.activePlacements where returned.contains(placement.sourceID) {
                self.renderFailures[placement.id] = nil
            }
            if !returned.isEmpty { self.proofPageErrors = [:] }
            self.sourceStates = states
            if !returned.isEmpty { self.refreshLargeImage() }
            if self.viewMode == .proof { self.refreshProofPreview() }
            self.scheduleVisibleThumbnails()
        }
    }

    /// Checks the files again only when the collection's files changed. Each check reads a few megabytes.
    func refreshSourceStatesIfNeeded() {
        guard let collection = activeCollection, checkedSources == Self.sourceKeys(collection) else {
            refreshSourceStates()
            return
        }
    }

    /// A picture that can't be drawn may have lost its file since the last check.
    func recheckSource(of placement: CollectionPlacement) {
        guard let source = activeCollection?.source(of: placement), state(for: placement) == .ready else { return }
        Task { [weak self] in
            let state = await Task.detached(priority: .utility) { source.state() }.value
            guard state != .ready, let self, self.activeCollection?.source(of: placement) == source else { return }
            self.sourceStates[source.id] = state
        }
    }

    private static func sourceKeys(_ collection: MediaCollection) -> Set<SourceKey> {
        Set(collection.sources.map { SourceKey(id: $0.id, path: $0.path, revision: $0.revision) })
    }

    // MARK: - Thumbnails

    func thumbKey(for placement: CollectionPlacement, in collection: MediaCollection) -> ThumbKey? {
        guard let source = collection.source(of: placement) else { return nil }
        let looks = collection.looks(for: placement)
        return ThumbKey(
            placementID: placement.id,
            path: source.path,
            revision: source.revision,
            frame: placement.frame,
            showsEdits: placement.showsEdits,
            sourceLook: looks.source.map(LookKey.init),
            collectionLook: looks.collection.map(LookKey.init),
            editsRevision: placement.showsEdits ? editsRevision : 0
        )
    }

    func thumbnail(for placement: CollectionPlacement) -> (image: CGImage?, isUpdating: Bool) {
        guard let collection = activeCollection, let key = thumbKey(for: placement, in: collection) else {
            return (nil, false)
        }
        if let exact = thumbCache[key] {
            return (exact, false)
        }
        let stale = lastKnownThumbs[placement.id]
        let loading = loadingPlacementIDs.contains(placement.id)
        return (stale, loading)
    }

    func tileAppeared(_ id: UUID) {
        visiblePlacementIDs.insert(id)
        scheduleVisibleThumbnails()
    }

    func tileDisappeared(_ id: UUID) {
        visiblePlacementIDs.remove(id)
        if let task = thumbTasks.removeValue(forKey: id) {
            task.cancel()
            loadingPlacementIDs.remove(id)
        }
    }

    func scheduleVisibleThumbnails() {
        guard workspace?.collectionsActive == true, let collection = activeCollection else { return }
        let visible = collection.placements.filter { visiblePlacementIDs.contains($0.id) }
        for placement in visible {
            guard thumbTasks.count < Self.maxConcurrentThumbTasks else { break }
            guard thumbTasks[placement.id] == nil else { continue }
            guard state(for: placement) == .ready else { continue }
            guard let key = thumbKey(for: placement, in: collection) else { continue }
            if thumbCache[key] != nil || renderFailures[placement.id]?.key == key { continue }
            startThumbnailTask(for: placement, key: key, in: collection)
        }
    }

    private func startThumbnailTask(for placement: CollectionPlacement, key: ThumbKey, in collection: MediaCollection) {
        let placementID = placement.id
        let currentRenderer = renderer
        loadingPlacementIDs.insert(placementID)
        thumbTasks[placementID] = Task { [weak self] in
            do {
                let image = try await currentRenderer.thumbnail(placement, in: collection, longEdge: 480)
                guard !Task.isCancelled, let self else { return }
                self.thumbTasks[placementID] = nil
                self.loadingPlacementIDs.remove(placementID)
                self.storeThumb(image, for: key)
                self.lastKnownThumbs[placementID] = image
                self.renderFailures[placementID] = nil
                self.thumbRevision &+= 1
                self.scheduleVisibleThumbnails()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.thumbTasks[placementID] = nil
                self.loadingPlacementIDs.remove(placementID)
                if !FailureText.isCancellation(error) {
                    self.renderFailures[placementID] = RenderFailure(key: key, reason: FailureText.plainReason(for: error))
                    self.recheckSource(of: placement)
                }
                self.scheduleVisibleThumbnails()
            }
        }
    }

    func storeThumb(_ image: CGImage, for key: ThumbKey) {
        thumbCache[key] = image
        thumbOrder.removeAll { $0 == key }
        thumbOrder.append(key)
        while thumbOrder.count > Self.thumbCacheLimit {
            let oldest = thumbOrder.removeFirst()
            if let removed = thumbCache.removeValue(forKey: oldest), lastKnownThumbs[oldest.placementID] === removed {
                lastKnownThumbs[oldest.placementID] = nil
            }
        }
    }

    // MARK: - Large View Rendering

    func refreshLargeImage() {
        guard workspace?.collectionsActive == true, viewMode == .large,
              let collection = activeCollection,
              let placement = currentPlacement ?? collection.placements.first,
              let key = thumbKey(for: placement, in: collection) else {
            clearLargeImage()
            return
        }
        let placementID = placement.id
        if largePlacementID != placementID {
            // Never leave the last picture up under this one's name.
            largeTask?.cancel()
            largeTask = nil
            largePlacementID = placementID
            largeImage = lastKnownThumbs[placementID]
        } else if largeTask != nil {
            // Finish the one being drawn, so dragging a slider keeps updating the picture, then draw the newest.
            largeNeedsRedraw = true
            return
        }
        largeNeedsRedraw = false
        let currentRenderer = renderer
        largeLoading = true
        largeError = nil
        largeTask = Task { [weak self] in
            do {
                let image = try await currentRenderer.thumbnail(placement, in: collection, longEdge: 2048)
                guard !Task.isCancelled, let self else { return }
                self.largeTask = nil
                self.largeImage = image
                self.largeLoading = false
                self.largeError = nil
                self.renderFailures[placementID] = nil
                if self.largeNeedsRedraw { self.refreshLargeImage() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.largeTask = nil
                self.largeLoading = false
                if !FailureText.isCancellation(error) {
                    let reason = FailureText.plainReason(for: error)
                    self.largeImage = nil
                    self.largeError = reason
                    self.renderFailures[placementID] = RenderFailure(key: key, reason: reason)
                    self.recheckSource(of: placement)
                }
                if self.largeNeedsRedraw { self.refreshLargeImage() }
            }
        }
    }

    func clearLargeImage() {
        largeTask?.cancel()
        largeTask = nil
        largeNeedsRedraw = false
        largeLoading = false
        largeError = nil
        largeImage = nil
        largePlacementID = nil
    }

    private func cancelThumbnails() {
        for task in thumbTasks.values { task.cancel() }
        thumbTasks = [:]
        loadingPlacementIDs = []
    }

    /// The page came on screen. Files may have changed or come back while it was away.
    func pageAppeared() {
        refreshSourceStates()
        scheduleVisibleThumbnails()
        refreshLargeImage()
        refreshProofPreview()
    }

    func pageDisappeared() {
        commitPendingGesture()
        cancelThumbnails()
        clearLargeImage()
        cancelProofTasks()
        cancelSearchThumbnails()
        if case .searching = searchPhase { clearSearch() }
        stateRefreshTask?.cancel()
    }

    /// Drops what belongs to one collection. A duplicate's pictures have the same IDs.
    func forgetShownPictures() {
        cancelThumbnails()
        clearLargeImage()
        cancelProofTasks()
        proofPageErrors = [:]
        lastKnownThumbs = [:]
        renderFailures = [:]
    }

    /// The next picture is drawn from the files and edits as they are now, never from a film already open.
    func dropRenderer() {
        _renderer = nil
        cancelThumbnails()
        clearLargeImage()
        clearProofCache()
    }

    // MARK: - Export

    func chooseDestinationDirectoryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.title = "Choose Export Folder"
        panel.message = "Choose where exported collection pictures will be saved."
        panel.prompt = "Choose"
        panel.directoryURL = destinationDirectory ?? resolvedExportDirectory?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url?.standardizedFileURL else { return }
        destinationDirectory = folder
        exportError = nil
    }

    func clearExportError() {
        exportError = nil
    }

    func clearLastExportCompletion() {
        lastExportCompletion = nil
    }

    func revealLastExportInFinder() {
        guard let completion = lastExportCompletion else { return }
        NSWorkspace.shared.activateFileViewerSelecting([completion.proof ?? completion.directory])
    }

    func startExport() {
        commitPendingGesture()
        guard let workspace, let collection = activeCollection, canExport else { return }
        guard let directory = resolvedExportDirectory else { return }

        var options = CollectionExportOptions()
        options.format = format.rawValue
        options.credited = false
        options.contactSheet = includeContactSheet
        let states = sourceStates
        options.skipsUnavailable = collection.sources.contains { (states[$0.id] ?? .ready) != .ready }
        for placement in collection.placements {
            options.excluded[placement.id] = renderError(for: placement)
        }
        var proofOptions = proof
        proofOptions.skipsUnavailable = options.skipsUnavailable
        proofOptions.excluded = options.excluded
        let proofFile = output == .proof ? freeProofFile(for: collection, in: directory) : nil

        let total = exportableCount
        exportError = nil
        lastExportCompletion = nil
        exportedCount = 0
        exportTotal = total
        exporting = true

        let jobTitle = proofFile == nil ? "Export \(collection.name)" : "Proof of \(collection.name)"
        let jobID = workspace.jobs.start(
            jobTitle,
            kind: .export,
            detail: directory.lastPathComponent,
            outputURL: proofFile ?? directory,
            scope: collection.name,
            sourceDestination: .exportQueue,
            cancellation: { [weak self] in
                self?.cancelExport()
            }
        )

        // The whole set uses the edits as they are now, even if one changes while it is saved.
        let edited = Set(collection.placements.filter(\.showsEdits).map(\.sourceID))
        var grades: [String: Grade] = [:]
        for source in collection.sources where edited.contains(source.id) { grades[source.path] = preparedGrade(for: source.url) }
        let currentRenderer = CollectionRenderer { [grades] in grades[$0.path] }
        let chosenOptions = options, chosenProof = proofOptions
        let project = projectGeneration
        exportTask = Task { [weak self] in
            do {
                let progress: @Sendable (Int, Int) async -> Void = { [weak self] done, count in
                    await self?.exportProgressed(done, of: count, job: jobID, project: project)
                }
                let completion: ExportCompletion
                if let proofFile {
                    let made = try await CollectionDelivery.proof(
                        collection, using: currentRenderer, to: proofFile, options: chosenProof, progress: progress)
                    completion = ExportCompletion(
                        directory: directory,
                        pictureCount: made.pages.count,
                        omittedCount: made.omitted.count,
                        proof: proofFile,
                        lowResolutionPages: made.lowResolution,
                        lowResolutionPictures: made.lowResolutionPictures
                    )
                } else {
                    let made = try await CollectionDelivery.export(
                        collection, using: currentRenderer, to: directory, options: chosenOptions, progress: progress)
                    completion = ExportCompletion(
                        directory: directory, pictureCount: made.pictures.count, omittedCount: made.omitted.count)
                }
                // The files are saved, even if Cancel came as they were.
                self?.exportEnded(completion, project: project)
                let saved = completion.proof ?? directory
                let noun = completion.proof == nil ? "picture" : "page"
                let count = "\(completion.pictureCount) \(noun)\(completion.pictureCount == 1 ? "" : "s")"
                workspace.jobs.finish(
                    jobID,
                    state: .completed,
                    detail: "Saved \(count)",
                    outputURL: saved,
                    attachment: ActivityAttachment(resultCount: completion.pictureCount),
                    actions: ActivityRowActions(onReveal: {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    })
                )
                workspace.succeeded(doing: "export the collection")
                luttyAnnounce("Saved \(count) to \(saved.lastPathComponent)")
            } catch {
                self?.exportEnded(nil, project: project)
                if FailureText.isCancellation(error) || Task.isCancelled {
                    workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
                } else {
                    let reason = FailureText.plainReason(for: error)
                    if self?.projectGeneration == project { self?.exportError = reason }
                    workspace.report(
                        error,
                        doing: "export the collection",
                        unaffected: "Your collection is unchanged.",
                        job: jobID
                    )
                }
            }
        }
    }

    private func exportProgressed(_ done: Int, of count: Int, job: UUID, project: Int) {
        if project == projectGeneration {
            exportedCount = done
            exportTotal = count
        }
        workspace?.jobs.updateFraction(
            job,
            fraction: count > 0 ? Double(done) / Double(count) : 0,
            detail: "Saving \(done) of \(count)"
        )
    }

    private func exportEnded(_ completion: ExportCompletion?, project: Int) {
        guard project == projectGeneration else { return }
        exporting = false
        exportTask = nil
        lastExportCompletion = completion
    }

    /// The export stays in progress until it has stopped writing.
    func cancelExport() {
        exportTask?.cancel()
    }

    func cancelExportAndWait() async {
        guard let task = exportTask else { return }
        task.cancel()
        await task.value
    }

    // MARK: - Cleanup

    /// Stops everything belonging to the open project. Work still finishing sees the new number and changes nothing.
    func cancelAllTasks() {
        projectGeneration += 1
        cancelThumbnails()
        clearLargeImage()
        cancelProofTasks()
        stateRefreshTask?.cancel()
        stateRefreshTask = nil
        reorderCommitTask?.cancel()
        reorderCommitTask = nil
        addTask?.cancel()
        addTask = nil
        stepTask?.cancel()
        stepTask = nil
        queuedSteps = 0
        exportTask?.cancel()
        exportTask = nil
        exporting = false
        exportedCount = 0
        exportTotal = 0
        checkedSources = []
    }

    func clearCaches() {
        thumbCache = [:]
        thumbOrder = []
        _renderer = nil
        forgetShownPictures()
        clearProofCache()
        thumbRevision &+= 1
    }

    /// A proof never replaces an earlier one.
    private func freeProofFile(for collection: MediaCollection, in directory: URL) -> URL {
        let name = sanitizedFolderName(collection.name) + " Proof"
        var file = directory.appending(path: name + ".pdf"), number = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = directory.appending(path: "\(name) \(number).pdf")
            number += 1
        }
        return file
    }

    private func sanitizedFolderName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Collection" : cleaned
    }

    private static func shortPath(_ url: URL) -> String {
        url.standardizedFileURL.pathComponents.filter { $0 != "/" }.suffix(2).joined(separator: "/")
    }
}

extension CollectionProofOptions.Page {
    var title: String {
        switch self {
        case .a4: "A4"
        case .a5: "A5"
        case .letter: "Letter"
        case .square: "Square"
        }
    }
}
