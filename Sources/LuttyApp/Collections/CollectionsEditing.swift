import AppKit
import CoreMedia
import Foundation
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttySemantic
import SwiftUI
import UniformTypeIdentifiers

/// Intake, selection, keyboard navigation, reordering, picture edits, source recovery and looks
/// for `CollectionsController`.
@MainActor
extension CollectionsController {
    // MARK: - Intake (Media & Find Frames)

    func addFromMedia(files rawFiles: [URL], to collectionID: UUID) {
        guard let workspace, let target = store[collectionID] else { return }
        commitPendingGesture()
        let ordered = orderMediaFiles(rawFiles, in: workspace)
        guard !ordered.isEmpty else { return }

        let currentSelection = workspace.selection
        let currentFilm = currentSelection.flatMap { GradeEngine.isVideo($0) ? $0 : nil }
        let currentFilmEdited = currentFilm.map { workspace.isEdited($0) } ?? false
        let currentFilmTime: (source: Double, edited: Double?)? = currentFilm.flatMap { _ in
            let displayed = workspace.overlayTime ?? workspace.playhead
            if workspace.grade.timeline.hasEdits {
                guard let sourceTime = workspace.grade.timeline.sourceTime(
                    at: displayed, sourceDuration: workspace.sourceDuration) else { return nil }
                return (max(0, sourceTime), displayed)
            }
            let exact = workspace.currentDisplayedFrameCMTime?.seconds ?? displayed
            return (max(0, exact), nil)
        }

        var photos: [URL] = []
        var skippedFilms = 0
        var includesCurrentFilm = false
        for url in ordered {
            if GradeEngine.isStill(url) {
                photos.append(url)
            } else if GradeEngine.isVideo(url) {
                if url == currentFilm {
                    includesCurrentFilm = true
                } else {
                    skippedFilms += 1
                }
            }
        }

        if photos.isEmpty && !includesCurrentFilm {
            let message = skippedFilms == 1
                ? "Open that video in Find Frames to choose frames for a collection."
                : "\(skippedFilms) films were left out. Choose their frames in Find Frames."
            workspace.reportWorkflowStatus(message)
            luttyAnnounce(message)
            return
        }

        let targetName = target.name
        // One after another, so adding more never drops the pictures still being read.
        let previous = addTask
        let project = projectGeneration
        addTask = Task { [weak self] in
            await previous?.value
            var additions: [CollectionAddition] = []
            var failures: [String] = []
            for url in ordered {
                guard !Task.isCancelled else { return }
                if GradeEngine.isStill(url) {
                    do {
                        let added = try await Task.detached(priority: .userInitiated) {
                            try CollectionIntake.photo(url, showsEdits: true)
                        }.value
                        additions.append(added)
                    } catch {
                        failures.append(FailureText.plainReason(for: error))
                    }
                } else if url == currentFilm, let timing = currentFilmTime {
                    do {
                        var frames = try await Task.detached(priority: .userInitiated) {
                            try await CollectionIntake.frames(url, at: [timing.source], showsEdits: currentFilmEdited)
                        }.value
                        if currentFilmEdited, let edited = timing.edited, !frames.isEmpty {
                            frames[0].placement.frame?.editedTime = edited
                        }
                        additions.append(contentsOf: frames)
                    } catch {
                        failures.append(FailureText.plainReason(for: error))
                    }
                } else if url == currentFilm {
                    failures.append("There is no film frame at the playhead.")
                }
            }
            guard !Task.isCancelled, let self, self.projectGeneration == project else { return }
            self.finishAdd(additions, to: collectionID, targetName: targetName,
                           skippedFilms: skippedFilms, hadFilmSettingsKept: false, failures: failures)
        }
    }

    func addFromFindFrames(controller: FrameFinderController, to collectionID: UUID) {
        guard let source = controller.activeSourceURL,
              let plan = controller.exportablePlanForCollection(),
              let target = store[collectionID] else { return }
        commitPendingGesture()
        let grade = controller.preparedGradeForCollection()
        let canonicalSource = CanonicalPath.standardized(source.path)
        let hadFilm = target.sources.contains { $0.path == canonicalSource }
        let targetName = target.name

        let previous = addTask
        let project = projectGeneration
        addTask = Task { [weak self] in
            await previous?.value
            do {
                let additions = try await Task.detached(priority: .userInitiated) {
                    try await CollectionIntake.picks(source, grade: grade, plan: plan)
                }.value
                guard !Task.isCancelled, let self, self.projectGeneration == project else { return }
                self.finishAdd(additions, to: collectionID, targetName: targetName,
                               skippedFilms: 0, hadFilmSettingsKept: hadFilm, failures: [])
            } catch {
                guard !Task.isCancelled, let self, self.projectGeneration == project else { return }
                let reason = FailureText.plainReason(for: error)
                self.workspace?.reportWorkflowStatus(reason)
                luttyAnnounce(reason)
            }
        }
    }

    func finishAdd(
        _ additions: [CollectionAddition],
        to collectionID: UUID,
        targetName: String,
        skippedFilms: Int,
        hadFilmSettingsKept: Bool,
        failures: [String]
    ) {
        guard store[collectionID] != nil else { return }
        guard !additions.isEmpty else {
            let reason = failures.first ?? "Nothing could be added to “\(targetName)”."
            workspace?.reportWorkflowStatus(reason)
            luttyAnnounce(reason)
            return
        }
        let label = additions.count == 1 ? "Add Picture" : "Add \(additions.count) Pictures"
        do {
            let addedIDs = try mutate { try $0.edit(collectionID, label) { try $0.add(additions) } }
            markRecent(collectionID)
            let duplicates = max(0, additions.count - addedIDs.count)
            var parts: [String] = []
            if !addedIDs.isEmpty {
                let noun = addedIDs.count == 1 ? "picture" : "pictures"
                parts.append("Added \(addedIDs.count) \(noun) to “\(targetName)”")
            } else {
                parts.append("Already in “\(targetName)”")
            }
            if duplicates > 0 && !addedIDs.isEmpty {
                parts.append("\(duplicates) already there")
            }
            if skippedFilms > 0 {
                let filmNoun = skippedFilms == 1 ? "1 film was" : "\(skippedFilms) films were"
                parts.append("\(filmNoun) left out — choose frames in Find Frames")
            }
            if let first = failures.first {
                parts.append(failures.count == 1 ? "1 couldn’t be added: \(first)" : "\(failures.count) couldn’t be added: \(first)")
            }
            if hadFilmSettingsKept && !addedIDs.isEmpty {
                parts.append("kept this film’s look in “\(targetName)”")
            }
            let message = parts.joined(separator: " · ")
            if addedIDs.isEmpty {
                workspace?.reportWorkflowStatus(message + ".")
                luttyAnnounce(message)
            } else {
                let openAction = isOpen && selectedCollectionID == collectionID
                    ? nil
                    : UndoNotice.Action(title: "Open", detail: "Opens “\(targetName)” in Collections.") { [weak self] in
                        self?.open(collectionID: collectionID)
                    }
                LayoutUndoNotices.shared.show(message, systemImage: "square.stack",
                                              secondaryAction: openAction, onUndo: undoIfLatest())
            }
        } catch {
            let reason = FailureText.plainReason(for: error)
            workspace?.reportWorkflowStatus(reason)
            luttyAnnounce(reason)
        }
    }

    // MARK: - Selection & Keyboard Navigation

    func click(_ id: UUID, modifiers: NSEvent.ModifierFlags = []) {
        let ids = activePlacements.map(\.id)
        guard let clickedIndex = ids.firstIndex(of: id) else { return }
        if modifiers.contains(.shift), let anchor = selectionAnchorID ?? currentPlacementID,
           let anchorIndex = ids.firstIndex(of: anchor) {
            let low = min(anchorIndex, clickedIndex)
            let high = max(anchorIndex, clickedIndex)
            selectedPlacementIDs = Set(ids[low...high])
            currentPlacementID = id
        } else if modifiers.contains(.command) {
            if selectedPlacementIDs.contains(id) {
                selectedPlacementIDs.remove(id)
                if currentPlacementID == id {
                    currentPlacementID = activePlacements.first { selectedPlacementIDs.contains($0.id) }?.id
                }
            } else {
                selectedPlacementIDs.insert(id)
                currentPlacementID = id
            }
            selectionAnchorID = id
        } else {
            selectedPlacementIDs = [id]
            currentPlacementID = id
            selectionAnchorID = id
        }
        steppedOrigins = [:]
        if viewMode == .large { refreshLargeImage() }
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func selectAll() {
        // The pages preview shows one picture and search results cover them, so nothing out of sight is selected.
        guard viewMode != .proof, !isSearchActive else { return }
        let ids = activePlacements.map(\.id)
        guard !ids.isEmpty else { return }
        selectedPlacementIDs = Set(ids)
        if currentPlacementID == nil { currentPlacementID = ids.first }
        selectionAnchorID = currentPlacementID
    }

    func clearSelection() {
        guard !selectedPlacementIDs.isEmpty || currentPlacementID != nil else { return }
        selectedPlacementIDs = []
        currentPlacementID = nil
        selectionAnchorID = nil
        steppedOrigins = [:]
        setViewMode(.grid)
    }

    func selectBlockedPictures() {
        // One at a time, because Locate… and Use Changed File work on one picture. Asking again goes to the next.
        let blockedIDs = blockedPlacementIDs
        let blocked = activePlacements.map(\.id).filter(blockedIDs.contains)
        guard let first = blocked.first else { return }
        let shown = selectedPlacementIDs.count == 1 ? blocked.firstIndex { selectedPlacementIDs.contains($0) } : nil
        let next = shown.map { blocked[($0 + 1) % blocked.count] } ?? first
        selectedPlacementIDs = [next]
        currentPlacementID = next
        selectionAnchorID = next
        setViewMode(.grid)
    }

    func navigate(_ direction: Direction, extending: Bool) {
        if viewMode == .proof {
            if proof.layout == .single {
                return stepProofSpread(by: direction == .left || direction == .up ? -1 : 1)
            }
            return stepProofPicture(direction)
        }
        let ids = activePlacements.map(\.id)
        guard !ids.isEmpty else { return }
        let cols = max(1, gridColumns)
        let delta: Int = switch direction {
        case .left: -1
        case .right: 1
        case .up: viewMode == .large ? -1 : -cols
        case .down: viewMode == .large ? 1 : cols
        }
        let nextIndex: Int
        if let current = currentPlacementID, let index = ids.firstIndex(of: current) {
            nextIndex = min(ids.count - 1, max(0, index + delta))
        } else {
            nextIndex = delta < 0 ? ids.count - 1 : 0
        }
        let target = ids[nextIndex]
        if extending && viewMode == .grid {
            let anchor = selectionAnchorID ?? currentPlacementID ?? target
            selectionAnchorID = anchor
            if let anchorIndex = ids.firstIndex(of: anchor) {
                let low = min(anchorIndex, nextIndex)
                let high = max(anchorIndex, nextIndex)
                selectedPlacementIDs = Set(ids[low...high])
            } else {
                selectedPlacementIDs.insert(target)
            }
            currentPlacementID = target
        } else {
            selectedPlacementIDs = [target]
            currentPlacementID = target
            selectionAnchorID = target
        }
        steppedOrigins = [:]
        if viewMode == .large { refreshLargeImage() }
    }

    // MARK: - Reorder (Keyboard Gesture & Drag)

    func reorderByKeys(_ direction: Direction) {
        beginLiveEdit("Reorder Pictures")
        guard var working = activeCollection, !selectedPlacementIDs.isEmpty else { return }
        if let pinnedIndex = working.placements.firstIndex(where: { selectedPlacementIDs.contains($0.id) && $0.isPinned }) {
            let message = "Picture \(pinnedIndex + 1) is pinned. Unpin it to move it."
            workspace?.reportWorkflowStatus(message)
            luttyAnnounce(message)
            return
        }
        let cols = max(1, viewMode == .proof ? CollectionProofPageLayout(proof).columns : gridColumns)
        let step: Int = switch direction {
        case .left: -1
        case .right: 1
        case .up: -cols
        case .down: cols
        }
        guard let firstSelected = working.placements.firstIndex(where: { selectedPlacementIDs.contains($0.id) }) else { return }
        var targetIndex = min(max(0, firstSelected + step), max(0, working.placements.count - 1))
        // Pinned pictures hold their places, so go past them.
        while working.placements.indices.contains(targetIndex + step.signum()), working.placements[targetIndex].isPinned {
            targetIndex += step.signum()
        }
        guard targetIndex != firstSelected else { return }
        do {
            try working.move(selectedPlacementIDs, to: targetIndex)
            liveCollection = working
            liveEditLabel = "Reorder Pictures"
            scheduleReorderCommit()
            if let newIndex = working.placements.firstIndex(where: { selectedPlacementIDs.contains($0.id) }) {
                luttyAnnounce("Moved to \(newIndex + 1) of \(working.placements.count)", group: "collections.reorder")
            }
        } catch {
            let reason = FailureText.plainReason(for: error)
            workspace?.reportWorkflowStatus(reason)
            luttyAnnounce(reason)
        }
    }

    /// A picture that is part of the selection takes the rest of it along.
    func draggedPictures(_ id: UUID) -> Set<UUID> {
        selectedPlacementIDs.contains(id) ? selectedPlacementIDs : [id]
    }

    /// Pictures dragged later land after the tile under the pointer, and pictures dragged earlier land before it. Nil
    /// over one of the dragged pictures, where nothing would move.
    func dropEdge(dragging id: UUID, onto target: Int) -> HorizontalEdge? {
        dropEdge(of: draggedPictures(id), onto: target)
    }

    private func dropEdge(of ids: Set<UUID>, onto target: Int) -> HorizontalEdge? {
        let placements = activePlacements
        guard placements.indices.contains(target), !ids.contains(placements[target].id),
              let first = placements.firstIndex(where: { ids.contains($0.id) }) else { return nil }
        return first < target ? .trailing : .leading
    }

    func dragReorder(ids: Set<UUID>, onto target: Int) {
        guard let collection = activeCollection, let edge = dropEdge(of: ids, onto: target) else { return }
        commitPendingGesture()
        if let pinnedIndex = collection.placements.firstIndex(where: { ids.contains($0.id) && $0.isPinned }) {
            let message = "Picture \(pinnedIndex + 1) is pinned. Unpin it to move it."
            workspace?.reportWorkflowStatus(message)
            luttyAnnounce(message)
            return
        }
        // `move` counts places in the finished order, where the dragged pictures no longer stand before the target and
        // pinned ones hold their slots.
        let placements = collection.placements
        let ahead = placements[..<(edge == .trailing ? target + 1 : target)].count { !$0.isPinned && !ids.contains($0.id) }
        let destination = placements.indices.first { index in
            index - placements[..<index].count { $0.isPinned } == ahead
        } ?? placements.count
        do {
            try mutate { try $0.edit(collection.id, "Reorder Pictures") { try $0.move(ids, to: destination) } }
            if let updated = activeCollection,
               let pos = updated.placements.firstIndex(where: { ids.contains($0.id) }) {
                luttyAnnounce("Moved to \(pos + 1) of \(updated.placements.count)")
            }
        } catch {
            let reason = FailureText.plainReason(for: error)
            workspace?.reportWorkflowStatus(reason)
            luttyAnnounce(reason)
        }
    }

    // MARK: - Picture Edits (Pin, Stars, Note, Remove, Repeat, Step, Show Edits)

    func togglePin(ids: Set<UUID>? = nil) {
        let targets = ids ?? selectedPlacementIDs
        guard let collection = activeCollection, !targets.isEmpty else { return }
        let allPinned = collection.placements.filter { targets.contains($0.id) }.allSatisfy(\.isPinned)
        let label = allPinned ? "Unpin Picture" : "Pin Picture"
        do {
            try mutate { try $0.edit(collection.id, label) { try $0.update(targets) { $0.isPinned = !allPinned } } }
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func setRating(_ rating: Int, ids: Set<UUID>? = nil) {
        let targets = ids ?? selectedPlacementIDs
        guard let collection = activeCollection, !targets.isEmpty else { return }
        let clamped = min(5, max(0, rating))
        let label = clamped == 0 ? "Clear Stars" : "Rate \(clamped) \(clamped == 1 ? "Star" : "Stars")"
        do {
            try mutate { try $0.edit(collection.id, label) { try $0.update(targets) { $0.rating = clamped } } }
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    /// Keeps a note as it is typed. Leaving the field, or any other change, makes it one undo step.
    func typeNote(_ note: String, for placementID: UUID) {
        guard activePlacements.contains(where: { $0.id == placementID && $0.note != note }) else { return }
        beginLiveEdit("Edit Note")
        guard var working = activeCollection else { return }
        do {
            try working.update([placementID]) { $0.note = note }
            liveCollection = working
            liveEditLabel = "Edit Note"
            workspace?.scheduleProjectSidecarSave()
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    /// Finishes a different edit still in progress, so each keeps its own undo step.
    private func beginLiveEdit(_ label: String) {
        if let liveEditLabel, liveEditLabel != label { commitPendingGesture() }
    }

    func removeSelected() {
        remove(ids: selectedPlacementIDs)
    }

    func remove(ids: Set<UUID>) {
        guard let collection = activeCollection, !ids.isEmpty else { return }
        let remaining = collection.placements.filter { !ids.contains($0.id) }
        let firstRemoved = collection.placements.firstIndex { ids.contains($0.id) } ?? 0
        let label = ids.count == 1 ? "Remove Picture" : "Remove \(ids.count) Pictures"
        do {
            try mutate { try $0.edit(collection.id, label) { try $0.remove(ids) } }
            if remaining.isEmpty {
                selectedPlacementIDs = []
                currentPlacementID = nil
                selectionAnchorID = nil
                viewMode = .grid
            } else {
                let next = remaining[min(firstRemoved, remaining.count - 1)].id
                selectedPlacementIDs = [next]
                currentPlacementID = next
                selectionAnchorID = next
            }
            if viewMode == .large { refreshLargeImage() }
            let noun = ids.count == 1 ? "1 picture" : "\(ids.count) pictures"
            LayoutUndoNotices.shared.show("Removed \(noun)", systemImage: "trash", onUndo: undoIfLatest())
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func repeatPlacement(_ id: UUID? = nil) {
        guard let collection = activeCollection,
              let targetID = id ?? currentPlacementID,
              let index = collection.placements.firstIndex(where: { $0.id == targetID }),
              let source = collection.source(of: collection.placements[index]) else { return }
        let original = collection.placements[index]
        let copy = CollectionPlacement(
            sourceID: original.sourceID,
            frame: original.frame,
            showsEdits: original.showsEdits,
            look: original.look,
            collectionLook: original.collectionLook,
            isPinned: false,
            rating: original.rating,
            note: original.note,
            focalPoint: original.focalPoint
        )
        let addition = CollectionAddition(source: source, placement: copy)
        do {
            let added = try mutate {
                try $0.edit(collection.id, "Repeat Picture") { try $0.add([addition], at: index + 1, repeats: true) }
            }
            if let newID = added.first {
                selectedPlacementIDs = [newID]
                currentPlacementID = newID
                selectionAnchorID = newID
            }
            luttyAnnounce("Repeated picture")
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func stepSelectedFrame(by count: Int) {
        guard selectedPlacementIDs.count == 1, let placement = currentPlacement, placement.frame != nil else { return }
        queuedSteps += count
        guard stepTask == nil else { return }
        commitPendingGesture()
        stepTask = Task { [weak self] in
            await self?.takeQueuedSteps()
            guard !Task.isCancelled else { return }
            self?.stepTask = nil
        }
    }

    private func takeQueuedSteps() async {
        while queuedSteps != 0, !Task.isCancelled {
            let count = queuedSteps
            queuedSteps = 0
            guard selectedPlacementIDs.count == 1, let collection = activeCollection, let placement = currentPlacement,
                  let frame = placement.frame, let source = collection.source(of: placement) else { return }
            do {
                let nextFrame = try await Task.detached(priority: .userInitiated) {
                    try await CollectionIntake.step(frame, by: count, in: source)
                }.value
                guard !Task.isCancelled else { return }
                // The picture may have been changed or removed while the frame was found.
                guard store[collection.id]?.placements.first(where: { $0.id == placement.id })?.frame == frame else { continue }
                guard nextFrame.value != frame.value || nextFrame.timescale != frame.timescale else {
                    luttyAnnounce(count < 0 ? "Start of film" : "End of film")
                    continue
                }
                try mutate {
                    try $0.edit(collection.id, count < 0 ? "Previous Frame" : "Next Frame") {
                        try $0.update([placement.id]) { $0.frame = nextFrame }
                    }
                }
                if steppedOrigins[placement.id] == nil, currentPlacementID == placement.id {
                    steppedOrigins[placement.id] = frame
                }
                refreshLargeImage()
                luttyAnnounce("Frame \(FrameSearch.timecode(nextFrame.seconds))", group: "collections.step")
            } catch {
                queuedSteps = 0
                guard !Task.isCancelled else { return }
                let reason = FailureText.plainReason(for: error)
                workspace?.reportWorkflowStatus(reason)
                luttyAnnounce(reason)
            }
        }
    }

    func revertSteppedFrame() {
        guard let collection = activeCollection,
              let placementID = currentPlacementID,
              let origin = steppedOrigins[placementID] else { return }
        do {
            try mutate {
                try $0.edit(collection.id, "Go Back to Added Frame") {
                    try $0.update([placementID]) { $0.frame = origin }
                }
            }
            steppedOrigins[placementID] = nil
            renderFailures[placementID] = nil
            refreshLargeImage()
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func setShowsEdits(_ showsEdits: Bool, forSourceID sourceID: UUID) {
        guard let collection = activeCollection else { return }
        let ids = Set(collection.placements.filter { $0.sourceID == sourceID }.map(\.id))
        guard !ids.isEmpty else { return }
        let label = showsEdits ? "Show With Edits" : "Show Original"
        do {
            try mutate { try $0.edit(collection.id, label) { try $0.update(ids) { $0.showsEdits = showsEdits } } }
            for id in ids { renderFailures[id] = nil }
            refreshLargeImage()
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func setShowsEdits(_ showsEdits: Bool, forPlacementIDs ids: Set<UUID>) {
        guard let collection = activeCollection, !ids.isEmpty else { return }
        let label = showsEdits ? "Show With Edits" : "Show Original"
        do {
            try mutate { try $0.edit(collection.id, label) { try $0.update(ids) { $0.showsEdits = showsEdits } } }
            for id in ids { renderFailures[id] = nil }
            refreshLargeImage()
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    // MARK: - Source Recovery (Missing / Changed)

    func acceptChangedSource(_ sourceID: UUID) {
        guard let collection = activeCollection,
              let source = collection.sources.first(where: { $0.id == sourceID }) else { return }
        let frames = collection.placements.filter { $0.sourceID == sourceID }.compactMap(\.frame)
        let collectionID = collection.id
        let project = projectGeneration
        Task { [weak self] in
            do {
                let revision = try await Task.detached(priority: .userInitiated) {
                    try await CollectionIntake.accept(source, frames: frames)
                }.value
                guard let self, self.projectGeneration == project else { return }
                try self.mutate {
                    try $0.edit(collectionID, "Use Changed File") {
                        try $0.updateSource(sourceID) { $0.revision = revision }
                    }
                }
                if self.selectedCollectionID == collectionID {
                    self.sourceStates[sourceID] = .ready
                    self.renderFailures = [:]
                }
                self.dropRenderer()
                self.scheduleVisibleThumbnails()
                self.refreshLargeImage()
                luttyAnnounce("Using changed \(source.name)")
            } catch {
                guard let self, self.projectGeneration == project else { return }
                let reason = FailureText.plainReason(for: error)
                self.workspace?.reportWorkflowStatus(reason)
                luttyAnnounce(reason)
            }
        }
    }

    func locateMissingSource(_ sourceID: UUID) {
        guard let collection = activeCollection,
              let source = collection.sources.first(where: { $0.id == sourceID }) else { return }
        // A file the project also lists as missing is relinked for the whole project, with its edits.
        if let workspace, workspace.missingFiles.contains(where: { CanonicalPath.standardized($0.path) == source.path }) {
            workspace.relink(source.url)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Locate \(source.name)"
        panel.message = "Find \(source.name)"
        panel.prompt = "Locate"
        let extensions = source.kind == .film ? MediaFormats.videoExtensions : MediaFormats.stillExtensions
        panel.allowedContentTypes = extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let replacement = panel.url?.standardizedFileURL else { return }
        let collectionID = collection.id
        let frames = collection.placements.filter { $0.sourceID == sourceID }.compactMap(\.frame)
        let project = projectGeneration
        Task { [weak self] in
            do {
                var probe = source
                probe.path = CanonicalPath.standardized(replacement.path)
                let revision = try await Task.detached(priority: .userInitiated) {
                    try await CollectionIntake.accept(probe, frames: frames)
                }.value
                guard let self, self.projectGeneration == project else { return }
                try self.mutate {
                    try $0.edit(collectionID, "Locate \(source.name)") {
                        try $0.updateSource(sourceID) {
                            $0.path = CanonicalPath.standardized(replacement.path)
                            $0.revision = revision
                        }
                    }
                }
                if self.selectedCollectionID == collectionID {
                    self.sourceStates[sourceID] = .ready
                    self.renderFailures = [:]
                }
                self.dropRenderer()
                self.scheduleVisibleThumbnails()
                self.refreshLargeImage()
                luttyAnnounce("Located \(replacement.lastPathComponent)")
            } catch {
                guard let self, self.projectGeneration == project else { return }
                let reason = FailureText.plainReason(for: error)
                self.workspace?.reportWorkflowStatus(reason)
                luttyAnnounce(reason)
            }
        }
    }

    // MARK: - Looks (Live Slider Drag + Single Undo Commit)

    func updateFilmLook(_ look: FrameLook?, forSourceID sourceID: UUID, live: Bool) {
        applyLookChange(label: "Change Film Look", live: live) { collection in
            try collection.updateSource(sourceID) { $0.look = look }
        }
    }

    func updateCollectionLook(_ look: FrameLook?, live: Bool) {
        applyLookChange(label: "Change Collection Look", live: live) { collection in
            collection.look = look
        }
    }

    func updatePlacementFilmLook(_ look: FrameLook?, for ids: Set<UUID>, live: Bool) {
        applyLookChange(label: "Change Picture Film Look", live: live) { collection in
            try collection.update(ids) { $0.look = look }
        }
    }

    func updatePlacementCollectionLook(_ look: FrameLook?, for ids: Set<UUID>, live: Bool) {
        applyLookChange(label: "Change Picture Collection Look", live: live) { collection in
            try collection.update(ids) { $0.collectionLook = look }
        }
    }

    func resetPlacementLooks(for ids: Set<UUID>) {
        applyLookChange(label: "Use Shared Looks", live: false) { collection in
            try collection.update(ids) {
                $0.look = nil
                $0.collectionLook = nil
            }
        }
    }

    private func applyLookChange(label: String, live: Bool, _ change: (inout MediaCollection) throws -> Void) {
        beginLiveEdit(label)
        guard var working = activeCollection else { return }
        do {
            try change(&working)
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
            return
        }
        liveCollection = working
        liveEditLabel = label
        if !live { commitPendingGesture() }
        scheduleVisibleThumbnails()
        refreshLargeImage()
    }

    // MARK: - Page Setup & Saved Page Styles

    func setProofPage(_ page: CollectionPageSize) {
        updatePageStyle(label: "Change Page Size", live: false) { $0.page = page }
    }

    func setProofPortrait(_ isPortrait: Bool) {
        updatePageStyle(label: "Change Page Orientation", live: false) { $0.isPortrait = isPortrait }
    }

    func setProofLayout(_ kind: CollectionPageLayout.Kind) {
        if case .contactSheet(let existing) = activePageStyle.layout {
            lastContactSheetColumns = existing
        }
        let target: CollectionPageLayout = switch kind {
        case .single: .single
        case .pair: .pair
        case .contactSheet: .contactSheet(columns: lastContactSheetColumns)
        }
        updatePageStyle(label: "Change Page Layout", live: false) { $0.layout = target }
    }

    func setProofContactSheetColumns(_ columns: Int, live: Bool) {
        let clamped = min(
            CollectionPageLayout.contactSheetColumns.upperBound,
            max(CollectionPageLayout.contactSheetColumns.lowerBound, columns)
        )
        lastContactSheetColumns = clamped
        updatePageStyle(label: "Change Contact Sheet Columns", live: live) {
            $0.layout = .contactSheet(columns: clamped)
        }
    }

    func setProofFills(_ fills: Bool) {
        updatePageStyle(label: fills ? "Fill Page Space" : "Fit Whole Picture", live: false) {
            $0.fills = fills
        }
    }

    func setFocalPoint(_ point: CollectionFocalPoint?, for placementID: UUID, live: Bool) {
        let normalized = point?.normalized
        let label = (!live && normalized == nil) ? "Centre Focal Point" : "Move Focal Point"
        if liveFocalPlacementID != placementID { commitPendingGesture() }
        beginLiveEdit(label)
        liveFocalPlacementID = placementID
        guard var working = activeCollection else { return }
        guard working.placements.contains(where: { $0.id == placementID && $0.focalPoint != normalized }) else {
            if !live { commitPendingGesture() }
            return
        }
        do {
            try working.update([placementID]) { $0.focalPoint = normalized }
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
            return
        }
        liveCollection = working
        liveEditLabel = label
        if !live { commitPendingGesture() }
        if viewMode == .proof { refreshProofPreview() }
    }

    func resetFocalPoint(for placementID: UUID) {
        guard let placement = activePlacements.first(where: { $0.id == placementID }),
              placement.focalPoint != nil else { return }
        setFocalPoint(nil, for: placementID, live: false)
        luttyAnnounce("Centred focal point", group: "collections.focalPoint")
    }

    func nudgeFocalPoint(for placementID: UUID, dx: Double, dy: Double) {
        guard let placement = activePlacements.first(where: { $0.id == placementID }) else { return }
        let current = placement.focalPoint ?? .centre
        let next = CollectionFocalPoint(x: current.x + dx, y: current.y + dy)
        setFocalPoint(next, for: placementID, live: false)
        luttyAnnounce(
            "Focal point \(Int((next.x * 100).rounded()))% horizontal, \(Int((next.y * 100).rounded()))% vertical",
            group: "collections.focalPoint"
        )
    }

    func setProofMargin(_ margin: Double, live: Bool) {
        let clamped = min(CollectionPageStyle.margins.upperBound, max(CollectionPageStyle.margins.lowerBound, margin))
        updatePageStyle(label: "Change Margin", live: live) { $0.margin = clamped }
    }

    func setProofCaptioned(_ captioned: Bool) {
        updatePageStyle(label: captioned ? "Add Captions" : "Remove Captions", live: false) { $0.captioned = captioned }
    }

    func setProofCredited(_ credited: Bool) {
        updatePageStyle(label: credited ? "Add Credits" : "Remove Credits", live: false) { $0.credited = credited }
    }

    private func updatePageStyle(label: String, live: Bool, _ change: (inout CollectionPageStyle) -> Void) {
        beginLiveEdit(label)
        guard var working = activeCollection else { return }
        var style = working.pageStyle ?? CollectionPageStyle()
        change(&style)
        let normalized: CollectionPageStyle? = style == CollectionPageStyle() ? nil : style
        guard working.pageStyle != normalized else { return }
        working.pageStyle = normalized
        liveCollection = working
        liveEditLabel = label
        if !live { commitPendingGesture() }
        handleProofOptionsChanged()
    }

    func effectivePageStyleForSaving() -> CollectionPageStyle {
        activeCollection?.effectivePageStyle() ?? CollectionPageStyle()
    }

    var matchingSavedPageStyle: SavedCollectionPageStyle? {
        let current = effectivePageStyleForSaving()
        return savedPageStyles.first { $0.style == current }
    }

    var canResetPageStyle: Bool {
        effectivePageStyleForSaving() != CollectionPageStyle()
    }

    func refreshSavedPageStyles() {
        let store = CollectionPageStyleStore.shared
        pageStylesLoadError = store.loadError
        savedPageStyles = store.allStyles()
    }

    func resetPageStyleToDefaults() {
        guard let collection = activeCollection else { return }
        commitPendingGesture()
        do {
            try mutate {
                try $0.edit(collection.id, "Reset Page Style") {
                    try $0.applyPageStyle(CollectionPageStyle())
                }
            }
            handleProofOptionsChanged()
            luttyAnnounce("Reset page style to defaults")
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }

    func promptSavePageStyle() {
        commitPendingGesture()
        refreshSavedPageStyles()
        guard pageStylesLoadError == nil else { return }
        let suggested = matchingSavedPageStyle?.name ?? "Page Style"
        pageStyleSheet = .save(initialName: suggested)
    }

    func promptRenamePageStyle(_ saved: SavedCollectionPageStyle) {
        commitPendingGesture()
        refreshSavedPageStyles()
        guard pageStylesLoadError == nil else { return }
        pageStyleSheet = .rename(currentName: saved.name)
    }

    func promptRemovePageStyle(_ saved: SavedCollectionPageStyle) {
        commitPendingGesture()
        refreshSavedPageStyles()
        guard pageStylesLoadError == nil else { return }
        pageStyleSheet = .remove(saved)
    }

    func saveCurrentPageStyle(named rawName: String, replace: Bool) throws -> SavedCollectionPageStyle {
        commitPendingGesture()
        let style = effectivePageStyleForSaving()
        let saved = try CollectionPageStyleStore.shared.save(style, named: rawName, replace: replace)
        refreshSavedPageStyles()
        luttyAnnounce("Saved page style \(saved.name)")
        return saved
    }

    func renamePageStyle(_ currentName: String, to newName: String) throws -> SavedCollectionPageStyle {
        let renamed = try CollectionPageStyleStore.shared.rename(currentName, to: newName)
        refreshSavedPageStyles()
        luttyAnnounce("Renamed page style to \(renamed.name)")
        return renamed
    }

    func removePageStyle(named name: String) throws {
        let removed = try CollectionPageStyleStore.shared.remove(named: name)
        refreshSavedPageStyles()
        luttyAnnounce("Removed page style \(removed.name)")
    }

    func requestApplyPageStyle(_ saved: SavedCollectionPageStyle) {
        commitPendingGesture()
        let missing = saved.style.missingFontRoles(in: FrameCredit.fontFamilies)
        if missing.creditFont != nil || missing.subtitleFont != nil {
            pageStyleSheet = .replaceMissingFonts(
                saved: saved,
                missingCreditFont: missing.creditFont,
                missingSubtitleFont: missing.subtitleFont
            )
            return
        }
        applyPageStyle(saved)
    }

    func applyPageStyle(
        _ saved: SavedCollectionPageStyle,
        creditFontOverride: String? = nil,
        subtitleFontOverride: String? = nil
    ) {
        guard let collection = activeCollection else { return }
        do {
            try mutate {
                try $0.edit(collection.id, "Apply Page Style") {
                    try $0.applyPageStyle(
                        saved.style,
                        creditFontOverride: creditFontOverride,
                        subtitleFontOverride: subtitleFontOverride
                    )
                }
            }
            handleProofOptionsChanged()
            luttyAnnounce("Applied page style \(saved.name)")
        } catch {
            workspace?.reportWorkflowStatus(FailureText.plainReason(for: error))
        }
    }
}
