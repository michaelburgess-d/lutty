import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import LuttyFoundation
import SwiftUI
import UniformTypeIdentifiers
import LuttyProject
import LuttyWorkflow

/// Recording edits, undo and redo, text overlays, and applying styles, recipes and
/// workflows to many files.
@MainActor
extension Workspace {
    func beginTextPreviewEdit(_ id: UUID) {
        if playing {
            let displayedTime = overlayTime
            stopTransport()
            invalidateNavigation()
            if let displayedTime { playhead = displayedTime }
        }
        selectedTextOverlay = id
    }

    func commitTextPreviewEdit(_ overlay: TextOverlay, replacing original: TextOverlay, on asset: URL, resized: Bool) {
        guard page == .text, selection == asset, overlay != original,
              let index = grade.textOverlays.firstIndex(of: original) else { return }
        var next = grade
        next.textOverlays[index] = overlay
        edit(resized ? "Resize Text Overlay" : "Move Text Overlay", scope: .text, grade: next)
    }

    func adjustTextOverlay(_ id: UUID, label: String, _ modify: (inout TextOverlay) -> Void) {
        guard let index = grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        modify(&next.textOverlays[index])
        guard next.textOverlays[index] != grade.textOverlays[index] else { return }
        selectedTextOverlay = id
        edit(label, scope: .text, grade: next)
    }

    func deleteTextOverlay(_ id: UUID) {
        guard let index = grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        next.textOverlays.remove(at: index)
        edit("Delete Overlay", scope: .text, grade: next)
        // Nothing takes its place, so pressing Delete again can't remove a title nobody chose.
        if selectedTextOverlay == id { selectedTextOverlay = nil }
    }

    func resetCurrentEdits() {
        guard let source = selection else { return }
        let originalTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) ?? playhead
        let wasEditedTimeline = grade.timeline.withoutShotVolumes.hasEdits
        let wasCropping = cropEditing
        cancelCrop()
        var reset = EditState.resettingSource(Grade(), to: sourceDefault(for: source))
        reset.layerStyles = importedLayerStyles
        reset.timeline.rippleDelete = rippleDelete
        cancelStylePreview()
        endMatchReferenceComparison()
        selectedStyleLayer = nil
        keepOnlyTimelineSelection(nil)
        videoEditDrillTarget = .clip
        isEditingTextOnCanvas = false
        styleBrush.enabled = false
        let historySequenceBefore = editHistory.entries.last?.sequence
        edit("Revert Edits", scope: .media, grade: reset, resetCuts: true)
        personalAutoStopSuggestions(for: source)
        if editHistory.entries.last?.sequence != historySequenceBefore {
            lastCommandNotice = "Reverted edits on \(source.itemName) — Undo restores"
        }
        exportReelCover = false
        syncMatchReferenceSession()
        if wasEditedTimeline, isVideo { reloadTimeline(source, at: originalTime) }
        if wasCropping { beginCrop() }
    }

    func openHistory() {
        showEditHistory = true
    }

    func addTextOverlay(_ preset: TextPreset) {
        guard selection != nil else { return }
        var overlay = preset.overlay().placed(clearOf: grade.textOverlays)
        if preset.defaultsToTimedOnVideo, isVideo, duration > 0 {
            let start = min(playhead, max(0, duration - 0.05))
            overlay.start = start
            overlay.end = min(duration, start + LuttySettings.shared.titleDefaultDurationSeconds)
        }
        var next = grade
        next.textOverlays.append(overlay)
        edit("Add " + preset.kind.title, scope: .text, grade: next)
        selectedTextOverlay = overlay.id
        LuttySectionRegistry.open("text.layers")
        TextInlineEditFocusBus.shared.focus(overlay.id, selectAll: true)
    }

    /// Add Title, from its key, the timeline or a menu: an opening title at the playhead, ready to type over.
    func addTitle() {
        guard selection != nil else { return }
        if cropEditing || retouchEditing || brushEditing, let reason = activeCanvasModeLockReason {
            reportWorkflowStatus(reason + ".")
            return
        }
        if multiPreviewEffective, page != .text { page = .text }
        addTextOverlay(.openingTitle)
        if let id = selectedTextOverlay, !multiPreviewEffective { typeOnPicture(id) }
    }

    /// Edit Words: types a title's words where the picture shows them. Words that still come from a preset are
    /// selected, ready to type over.
    func typeOnPicture(_ id: UUID) {
        guard let overlay = grade.textOverlays.first(where: { $0.id == id }) else { return }
        TextInlineEditFocusBus.shared.typeOnCanvas(id, selectAll: overlay.isPlaceholderText)
        // Publishes, so the viewer takes the request even when this title was already selected.
        selectedTextOverlay = id
    }

    /// Commits one named edit. Give a slider's edits a `mergeKey`: those with the same key become one undo step and
    /// one Automation step for the whole drag, or while they arrive within the history's merge time.
    /// `leavesTimedItems` says a timeline edit was made with "Keep titles and effects in step" off, so a workflow
    /// recorded from it leaves them alone too.
    func edit(_ label: String, scope: EditScope, grade next: Grade, resetCuts: Bool = false,
              leavesTimedItems: Bool = false, mergeKey: String? = nil) {
        editIntent = (label, scope, resetCuts, leavesTimedItems, mergeKey)
        grade = next
        editIntent = nil
    }

    var currentEditScope: EditScope? {
        switch page {
        case .media: .media
        case .looks: .styles
        case .touchUp, .picture: .picture
        case .video, .videoEffects: .timeline
        case .audio: .audio
        case .text: .text
        case .batch: .batch
        default: nil
        }
    }

    /// What Undo and Redo change on the current tab, scoped to the active project's `ProjectKind` (Plan 103.4):
    /// - `.mediaEdit`: `.edits` (or `.workflowGraph` in Workflows › Graph). Never `.reel`, `.composite`, or `.recordCapture`.
    /// - `.reel`: `.reel` on Compose and Export, `.workflowGraph` in Workflows › Graph, and `.edits` on source-clip tabs.
    /// - `.composite`: `.composite` on Compose and Export, `.recordCapture` on Record › Capture (while idle),
    ///   `.workflowGraph` in Workflows › Graph, and `.edits` on source-clip tabs.
    /// - `.stream`: `.recordCapture` whenever on Record, `.edits` elsewhere.
    /// The rail arrows, the Edit menu, the History popover, and the keyboard shortcuts all route through this.
    var historyDocument: HistoryDocument {
        if collectionsActive {
            return .collections
        }
        if page == .automation, automation.viewMode == .graph, activeProject?.kind != .stream {
            return .workflowGraph
        }
        switch activeProject?.kind {
        case .mediaEdit:
            return .edits
        case .reel:
            return (page == .unify || page == .export) ? .reel : .edits
        case .composite:
            if page == .unify || page == .export || isCompositeActive {
                return .composite
            }
            if page == .record {
                if loadedRecord?.section == .composite {
                    return .composite
                }
                let phase = loadedRecord?.phase.kind ?? .idle
                return phase == .idle ? .recordCapture : .edits
            }
            return .edits
        case .stream:
            return page == .record ? .recordCapture : .edits
        case nil:
            if isCompositeActive {
                return .composite
            }
            return WorkspaceSurface.historyDocument(
                page: page.automationName,
                recordSection: page == .record ? (loadedRecord?.section ?? .capture) : nil,
                recordPhase: page == .record ? (loadedRecord?.phase.kind ?? .idle) : nil
            )
        }
    }

    /// Formatted Undo title for the active `historyDocument`, prefixed with the active domain when inside a
    /// Reel, Talk & Composite, or Live Stream project (Plan 103.4). `nil` when nothing can be undone.
    var activeUndoTitle: String? {
        if clipsActive { return formattedClipsHistoryTitle(for: .undo) }
        return formattedHistoryTitle(for: .undo, document: historyDocument)
    }

    /// Formatted Redo title for the active `historyDocument`, prefixed with the active domain when inside a
    /// Reel, Talk & Composite, or Live Stream project (Plan 103.4). `nil` when nothing can be redone.
    var activeRedoTitle: String? {
        if clipsActive { return formattedClipsHistoryTitle(for: .redo) }
        return formattedHistoryTitle(for: .redo, document: historyDocument)
    }

    func formattedClipsHistoryTitle(for direction: EditDirection, rawTitle: String? = nil) -> String? {
        guard clipsLoaded else { return nil }
        let canApply = direction == .undo ? clips.canUndo : clips.canRedo
        guard canApply else { return nil }
        let raw = rawTitle ?? (direction == .undo ? clips.undoTitle : clips.redoTitle)
        let action = raw.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Clip Change"
        return "\(direction.title) Clip Sequence · \(action)"
    }

    /// Formats the next Undo or Redo title for `document`, returning `nil` when that domain has nothing to apply.
    func formattedHistoryTitle(for direction: EditDirection, document: HistoryDocument) -> String? {
        switch document {
        case .reel:
            guard unifyLoaded else { return nil }
            let canApply = direction == .undo ? unify.canUndo : unify.canRedo
            guard canApply else { return nil }
            let raw = direction == .undo ? unify.undoTitle : unify.redoTitle
            return formattedDomainHistoryTitle(for: direction, document: .reel, rawTitle: raw)
        case .composite:
            guard let composite = loadedRecord?.composite else { return nil }
            let canApply = direction == .undo ? composite.canUndo : composite.canRedo
            guard canApply else { return nil }
            let raw = direction == .undo ? composite.undoTitle : composite.redoTitle
            return formattedDomainHistoryTitle(for: direction, document: .composite, rawTitle: raw)
        case .recordCapture:
            guard let record = loadedRecord else { return nil }
            let canApply = direction == .undo ? record.canUndoLayout : record.canRedoLayout
            guard canApply else { return nil }
            let raw = direction == .undo ? record.undoLayoutTitle : record.redoLayoutTitle
            return formattedDomainHistoryTitle(for: direction, document: .recordCapture, rawTitle: raw)
        case .workflowGraph:
            let canApply = direction == .undo ? automation.canUndoGraph : automation.canRedoGraph
            guard canApply else { return nil }
            let raw = direction == .undo ? automation.undoGraphTitle : automation.redoGraphTitle
            return formattedDomainHistoryTitle(for: direction, document: .workflowGraph, rawTitle: raw)
        case .collections:
            guard collectionsLoaded else { return nil }
            let canApply = direction == .undo ? collections.canUndo : collections.canRedo
            guard canApply else { return nil }
            let raw = direction == .undo ? collections.undoTitle : collections.redoTitle
            return formattedDomainHistoryTitle(for: direction, document: .collections, rawTitle: raw)
        case .edits:
            if direction == .undo, cropEditing, autoFrameUndo != nil {
                return formattedPendingAutoFrameUndoTitle()
            }
            let availability = editHistory.availability(direction)
            guard availability.canApply, let entry = availability.entry else { return nil }
            return formattedEditHistoryTitle(for: direction, entry: entry)
        }
    }

    /// Formats a non-`.edits` history title with its unambiguous domain prefix (`Reel`, `Composite`,
    /// `Capture Layout`, `Stream Layout`, or `Workflow`).
    func formattedDomainHistoryTitle(for direction: EditDirection, document: HistoryDocument, rawTitle: String?) -> String {
        let domainLabel: String = switch document {
        case .reel:
            "Reel"
        case .composite:
            "Composite"
        case .recordCapture:
            activeProject?.kind == .stream ? "Stream Layout" : "Capture Layout"
        case .workflowGraph:
            "Workflow"
        case .collections:
            "Collection"
        case .edits:
            "Clip"
        }
        let fallbackAction: String = switch document {
        case .reel: "Reel Change"
        case .composite: "Composite Change"
        case .recordCapture: "Layout Change"
        case .workflowGraph: "Graph Change"
        case .collections: "Collection Change"
        case .edits: "Edit"
        }
        let action = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? fallbackAction
        return "\(direction.title) \(domainLabel) · \(action)"
    }

    /// Formats an `EditHistoryEntry` action summary without the leading `"Undo "`/`"Redo "` verb.
    /// Inside `.reel` and `.composite` projects, prefixes the clip target (`"Clip (<filename>) · <action>"`)
    /// so clip edits stay visually distinct from composition edits; in `.mediaEdit` keeps `"<action> · <target>"`.
    func formattedEditHistoryAction(for entry: EditHistoryEntry) -> String {
        let entry = entry.showing(picturePairs.shown)
        switch activeProject?.kind {
        case .reel, .composite:
            if entry.media.count == 1 {
                return "Clip (\(entry.media[0].itemName)) · \(entry.label)"
            } else if entry.media.count > 1 {
                return "Clips (\(entry.media.count) files) · \(entry.label)"
            } else {
                return entry.label
            }
        case .mediaEdit, .stream, nil:
            return EditHistoryLabelFormatter.actionTitle(for: entry)
        }
    }

    /// The picture Undo and Redo go to: the one they changed, or in Cull the burst they changed.
    private func pictureToShow(afterChanging files: Set<URL>) -> URL? {
        let changed = Set(files.map(picturePairs.shown))
        guard changed.count != 1 else { return changed.first }
        guard cullActive, let burst = changed.first.flatMap({ cull.burstKeys[$0] }),
              changed.allSatisfy({ cull.burstKeys[$0] == burst }) else { return nil }
        return cull.rows(for: visibleMedia).first { !changed.isDisjoint(with: $0.members) }?.id
    }

    /// Formats an `EditHistoryEntry` Undo/Redo label respecting the active project kind (Plan 103.4).
    func formattedEditHistoryTitle(for direction: EditDirection, entry: EditHistoryEntry) -> String {
        "\(direction.title) \(formattedEditHistoryAction(for: entry))"
    }

    /// Formats the History popover's `"Next Undo: ..."` header line respecting the active project kind.
    func formattedEditHistoryNextHeader(for direction: EditDirection, entry: EditHistoryEntry) -> String {
        "Next \(direction.title): \(formattedEditHistoryAction(for: entry)) (\(entry.scope.title))"
    }

    private func formattedPendingAutoFrameUndoTitle() -> String {
        switch activeProject?.kind {
        case .reel, .composite:
            if let filename = selection?.itemName {
                return "Undo Clip (\(filename)) · Auto Frame"
            }
            return "Undo Clip · Auto Frame"
        case .mediaEdit, .stream, nil:
            return "Undo Auto Frame"
        }
    }

    /// Undo or redo on the current tab's history. The labelled history browser still applies edits explicitly.
    func performHistory(_ direction: EditDirection) {
        if clipsActive {
            let label = direction == .undo ? clips.undo() : clips.redo()
            if let label {
                let action = Self.strippingHistoryPrefix(label, direction: direction)
                setHistoryNotice(direction, actionTitle: "Clip Sequence · \(action)")
            }
            return
        }
        performHistory(direction, document: historyDocument)
    }

    /// Undo or redo on a specific `HistoryDocument`, used by `performHistory(_:)` and the History popover's
    /// domain switcher in `.reel` and `.composite` projects.
    func performHistory(_ direction: EditDirection, document: HistoryDocument) {
        switch document {
        case .reel:
            let canApply = direction == .undo ? unify.canUndo : unify.canRedo
            let rawTitle = direction == .undo ? unify.undoTitle : unify.redoTitle
            if direction == .undo { unify.undo() } else { unify.redo() }
            if canApply {
                let action = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Reel Change"
                setHistoryNotice(direction, actionTitle: "Reel · \(action)")
            }
        case .composite:
            let composite = record.composite
            let canApply = direction == .undo ? composite.canUndo : composite.canRedo
            let rawTitle = direction == .undo ? composite.undoTitle : composite.redoTitle
            if direction == .undo { composite.undo() } else { composite.redo() }
            if canApply {
                let action = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Composite Change"
                setHistoryNotice(direction, actionTitle: "Composite · \(action)")
            }
        case .recordCapture:
            let canApply = direction == .undo ? record.canUndoLayout : record.canRedoLayout
            let rawTitle = direction == .undo ? record.undoLayoutTitle : record.redoLayoutTitle
            if direction == .undo { record.undoLayout() } else { record.redoLayout() }
            if canApply {
                let domain = activeProject?.kind == .stream ? "Stream Layout" : "Capture Layout"
                let action = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Layout Change"
                setHistoryNotice(direction, actionTitle: "\(domain) · \(action)")
            }
        case .workflowGraph:
            let canApply = direction == .undo ? automation.canUndoGraph : automation.canRedoGraph
            let rawTitle = direction == .undo ? automation.undoGraphTitle : automation.redoGraphTitle
            if direction == .undo { automation.undoGraph() } else { automation.redoGraph() }
            if canApply {
                let action = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Graph Change"
                setHistoryNotice(direction, actionTitle: "Workflow · \(action)")
            }
        case .collections:
            let label = direction == .undo ? collections.undo() : collections.redo()
            if let label {
                let action = Self.strippingHistoryPrefix(label, direction: direction)
                setHistoryNotice(direction, actionTitle: "Collection · \(action)")
            }
        case .edits:
            applyHistory(direction)
        }
    }

    /// Undo or redo `steps` entries on Reel history (`HCI-B18`).
    func performReelHistory(_ direction: EditDirection, steps: Int) {
        guard steps > 0 else { return }
        var applied = 0
        var lastAction = "Reel Change"
        for _ in 0..<steps {
            let canApply = direction == .undo ? unify.canUndo : unify.canRedo
            guard canApply else { break }
            let rawTitle = direction == .undo ? unify.undoTitle : unify.redoTitle
            lastAction = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Reel Change"
            if direction == .undo { unify.undo() } else { unify.redo() }
            applied += 1
        }
        if applied == 1 {
            setHistoryNotice(direction, actionTitle: "Reel · \(lastAction)")
        } else if applied > 1 {
            setHistoryNotice(direction, actionTitle: "Reel · \(applied) changes")
        }
    }

    /// Undo or redo `steps` entries on Composite history (`HCI-B18`).
    func performCompositeHistory(_ direction: EditDirection, steps: Int) {
        guard steps > 0 else { return }
        let composite = record.composite
        let available = direction == .undo ? composite.undoLabels.count : composite.redoLabels.count
        let applied = min(steps, available)
        guard applied > 0 else { return }
        let rawTitle = direction == .undo ? composite.undoTitle : composite.redoTitle
        if direction == .undo {
            composite.undo(steps: applied)
        } else {
            composite.redo(steps: applied)
        }
        if applied == 1 {
            let action = rawTitle.map { Self.strippingHistoryPrefix($0, direction: direction) } ?? "Composite Change"
            setHistoryNotice(direction, actionTitle: "Composite · \(action)")
        } else {
            setHistoryNotice(direction, actionTitle: "Composite · \(applied) changes")
        }
    }

    static func strippingHistoryPrefix(_ title: String, direction: EditDirection) -> String {
        let prefix = direction == .undo ? "Undo " : "Redo "
        if title.hasPrefix(prefix) {
            let trimmed = String(title.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        return title
    }

    private func setHistoryNotice(_ direction: EditDirection, actionTitle: String) {
        let verb = direction == .undo ? "Undid" : "Redid"
        let notice = "\(verb): \(actionTitle)"
        lastCommandNotice = notice
        // The words beside the arrows are hidden in a narrow window.
        notices.showResult(notice)
        luttyAnnounce("\(verb) \(actionTitle)")
    }

    func applyHistory(_ direction: EditDirection, scope: EditScope? = nil, through target: UUID? = nil) {
        finishPendingRetouchCommits()
        if direction == .undo, scope == nil, target == nil, revertAutoFrameSuggestion() {
            let action = Self.strippingHistoryPrefix(formattedPendingAutoFrameUndoTitle(), direction: .undo)
            setHistoryNotice(.undo, actionTitle: action)
            return
        }
        let resumeCrop = cropEditing
        if resumeCrop { finishCrop() }
        defer { if resumeCrop, page == .picture { beginCrop() } }
        var history = editHistory
        guard let application = history.perform(
            direction, scope: scope, through: target,
            current: { url in
                if let deleted = projectSession.deletedVirtualCopies[url] {
                    var restored = savedGrade(deleted.edit, for: url)
                    restored.layerStyles = importedLayerStyles
                    return restored
                }
                return resolvedGrade(for: url)
            },
            currentMoments: { projectSession.deletedVirtualCopies[$0]?.moments?.moments ?? clipMoments(for: $0) },
            currentMark: { projectSession.deletedVirtualCopies[$0]?.mark ?? workflow.mark(for: $0) },
            currentNotes: { projectSession.deletedVirtualCopies[$0]?.postNotes ?? postNotes(for: $0) },
            currentSnapshots: { Self.encoded(projectSession.deletedVirtualCopies[$0]?.edit.snapshots ?? snapshots(for: $0)) },
            currentName: { projectSession.deletedVirtualCopies[$0]?.edit.virtualCopy?.name ?? virtualCopyName(of: $0) }
        ) else {
            let next = editHistory.availability(direction, scope: scope, target: target)
            if let problem = next.reason ?? next.entry.map({
                "“\($0.label)” can’t be \(direction == .undo ? "undone" : "redone") because the edit has changed since."
            }) {
                status = problem
                luttyAnnounce(problem)
            }
            return
        }
        let relinked = Set(application.relinks.flatMap { [$0.from, $0.to] })
        let mixed = application.membership.contains { relinked.contains($0.media.mediaFile) }
            ? "A file was relinked and added or removed in these steps. Take them one at a time." : nil
        if let problem = mixed ?? historyMembershipProblem(application.membership, renames: application.renames)
            ?? historyRenameProblem(application.renames)
            ?? historyRelinkProblem(application.relinks, direction) {
            status = problem
            luttyAnnounce(problem)
            return
        }
        let returning = application.membership.filter(\.isAdded).map(\.media)
        if needsSavedEdits(returning) {
            loadSavedEdits(returning) { [weak self] in self?.applyHistory(direction, scope: scope, through: target) }
            return
        }
        guard saveHistoryRelinks(application.relinks, direction) else { return }
        editHistory = history
        if let target = automation.recordingAsset {
            let updatedGrade = application.grades[target]
            let updatedMoments = application.moments[target]
            if updatedGrade != nil || updatedMoments != nil {
                let before = resolvedGrade(for: target)
                automation.capture(asset: target, before: before, after: updatedGrade ?? before,
                                   title: direction.title + " Edit", mergeKey: nil,
                                   moments: updatedMoments.map { (clipMoments(for: target), $0) })
            }
        }
        let currentSelection = selection
        let undonePictures = direction == .undo
            ? Dictionary(uniqueKeysWithValues: application.grades.keys.map { ($0, resolvedGrade(for: $0).picture) }) : [:]
        let originalTimeline = grade.timeline
        let originalTime = originalTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        applyingEditHistory = true
        defer { applyingEditHistory = false }
        let styles = currentStyles
        // Returning copies need their edit row back before grades, marks or snapshots from the same jump write over it.
        for change in application.membership where (change.isAdded || change.keepsSavedCopy) && !media.contains(change.media)
            && VirtualCopyKey.isCopy(change.media.path) {
            if !change.isAdded || (try? change.media.mediaFile.resourceValues(forKeys: [.contentModificationDateKey])) != nil {
                saveReturnedVirtualCopy(change.media)
            }
        }
        for (url, recorded) in application.grades {
            // History holds looks as they were parsed then; a style file reloaded since renders its current revision.
            let decision = recorded.refreshingStyles(styles)
            if updateDeletedVirtualCopy(url, {
                var edit = libraryEdit(decision, bookmark: $0.edit.bookmark, unknownFields: $0.edit.unknownFields)
                edit.snapshots = $0.edit.snapshots
                edit.virtualCopy = $0.edit.virtualCopy
                $0.edit = edit
            }) { continue }
            decisions[url] = decision
            if url == currentSelection {
                let previousCover = grade.reelCover
                grade = decision
                if previousCover != decision.reelCover {
                    exportReelCover = decision.reelCover != nil
                }
                repairEditSelection()
            } else {
                saveDecision(decision, for: url)
            }
        }
        for (url, moments) in application.moments {
            if updateDeletedVirtualCopy(url, {
                $0.moments = moments.moments.isEmpty ? nil : .init(moments: moments, bookmark: $0.edit.bookmark)
            }) { continue }
            saveMoments(moments, for: url)
            self.moments.notifyCommittedChanged(for: url)
        }
        let marks = application.marks.filter { url, mark in
            !updateDeletedVirtualCopy(url) { $0.mark = mark == .unmarked ? nil : mark }
        }
        if !marks.isEmpty { applyHistoryMarks(marks) }
        let notes = application.notes.filter { url, notes in
            !updateDeletedVirtualCopy(url) { $0.postNotes = notes == PostNotes() ? nil : notes }
        }
        if !notes.isEmpty { applyHistoryNotes(notes) }
        applyHistorySnapshots(application.snapshots)
        applyHistoryRenames(application.renames)
        if let order = application.order { saveFinishOrder(order) }
        if let clocks = application.clocks { saveCameraClocks(clocks) }
        let lost = applyHistoryMembership(application.membership)
        let affected = Set(application.grades.keys)
            .union(application.moments.keys)
            .union(application.marks.keys)
            .union(application.notes.keys)
            .union(application.snapshots.keys)
            .union(application.renames.keys)
            .union(application.membership.map(\.media))
            .union(applyHistoryRelinks(application.relinks, direction))
        if let currentSelection, application.grades[currentSelection] != nil,
           application.relinks.isEmpty, isVideo,
           grade.timeline.withoutShotVolumes != originalTimeline.withoutShotVolumes {
            let time = originalTime.flatMap { grade.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration) }
            reloadTimeline(currentSelection, at: time ?? playhead)
        } else if let target = pictureToShow(afterChanging: affected),
                  target != currentSelection, media.contains(target) {
            select(target)
        }
        scheduleLibraryWrite()
        refreshActiveShotMatchStale()
        if direction == .undo {
            personalAutoDidUndo(undone: undonePictures)
        }
        let actionTitle: String = if application.entries.count == 1 {
            formattedEditHistoryAction(for: application.entries[0])
        } else if application.entries.count > 1 {
            "\(application.entries.count) edits"
        } else {
            "Edit"
        }
        setHistoryNotice(direction, actionTitle: actionTitle)
        status = direction == .undo ? "Edit undone." : "Edit redone."
        if let first = lost.first {
            status = lost.count == 1
                ? "\(first.itemName) isn’t where it was, so it couldn’t be put back."
                : "\(lost.count) files aren’t where they were, so they couldn’t be put back."
        }
    }

    func repairEditSelection() {
        repairStyleSelection()
        if !grade.textOverlays.contains(where: { $0.id == selectedTextOverlay }) {
            selectedTextOverlay = nil
            isEditingTextOnCanvas = false
        }
        if !timelineSegments.contains(where: { $0.id == selectedTimelineSegment }) { selectedTimelineSegment = nil }
        if let transID = selectedTransitionSectionID,
           !timelineSegments.contains(where: { $0.sectionID == transID }) {
            selectedTransitionSectionID = nil
        }
        if let fxID = selectedVideoFXID,
           !grade.videoFX.contains(where: { $0.id == fxID }) {
            selectedVideoFXID = nil
        }
        if let keyframe = selectedTimelineKeyframeID, timelineKeyframe(id: keyframe) == nil {
            selectedTimelineKeyframeID = nil
        }
        switch videoEditDrillTarget {
        case .clip:
            break
        case .shot(let id):
            if !timelineSegments.contains(where: { $0.id == id }) { videoEditDrillTarget = .clip }
        case .transition(let id):
            if !timelineSegments.contains(where: { $0.sectionID == id }) { videoEditDrillTarget = .clip }
        case .textOverlay(let id):
            if !grade.textOverlays.contains(where: { $0.id == id }) { videoEditDrillTarget = .clip }
        }
        if !grade.retouch.contains(where: { $0.id == selectedRetouchSpot }) { selectedRetouchSpot = nil }
        if !grade.retouchOperations.contains(where: { $0.id == selectedRetouchOperation }) { selectedRetouchOperation = nil }
        syncMatchReferenceSession()
    }

    /// Records `changes` as one undo step and writes `grades`. With `recordAutomation` false, a workflow recording
    /// does not capture the change as a per-file step, because the caller records its own step.
    func applyGradeChanges(_ changes: [EditHistoryChange], grades: [URL: Grade], label: String, scope: EditScope,
                           moments: [URL: ClipMoments] = [:], enhance: EnhanceRecording? = nil,
                           recordAutomation: Bool = true, propagateLinkedLooks: Bool = true) {
        var recordedChanges = changes
        var recordedGrades = grades
        if propagateLinkedLooks {
            let linked = LinkedLooks.propagating(&recordedChanges) { id in
                linkedLookMembers(for: id)
            }
            for (original, updated) in zip(changes, recordedChanges) {
                if recordedGrades[updated.media] != nil
                    || EditHistoryChange(media: updated.media, before: original.after, after: updated.after).inferredScope != nil {
                    recordedGrades[updated.media] = updated.after
                }
            }
            for change in linked {
                recordedGrades[change.media] = change.after
            }
        }
        guard editHistory.record(recordedChanges, label: label, scope: scope) else { return }
        if recordAutomation, let target = automation.recordingAsset,
           let change = changes.first(where: { $0.media == target }) {
            let momentsChange = change.beforeMoments != change.afterMoments ? (change.beforeMoments, change.afterMoments) : nil
            automation.capture(asset: target, before: change.before, after: change.after, title: label, mergeKey: nil,
                               moments: momentsChange, enhance: enhance)
        }
        applyingEditHistory = true
        defer { applyingEditHistory = false }
        let styles = currentStyles
        for (url, prepared) in recordedGrades {
            let decision = prepared.refreshingStyles(styles)
            decisions[url] = decision
            if url == selection {
                let previousCover = grade.reelCover
                grade = decision
                if previousCover != decision.reelCover {
                    exportReelCover = decision.reelCover != nil
                }
                repairEditSelection()
            } else {
                saveDecision(decision, for: url)
            }
        }
        for (url, value) in moments {
            saveMoments(value, for: url)
            self.moments.notifyCommittedChanged(for: url)
        }
        scheduleLibraryWrite()
        refreshActiveShotMatchStale()
        personalAutoExternalGradesApplied(recordedChanges)
    }

    // MARK: - Linked Looks

    /// False while a file's persisted SQLite edits have not loaded yet, so linked-look updates never overwrite them.
    func isLibraryFileLoaded(_ file: URL) -> Bool {
        !saveEnabled || loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath(file.path))
    }

    /// Reads `lookLink` without building a full `Grade`, keeping slider drags and UI checks fast on large libraries.
    func lookLinkID(for file: URL) -> UUID? {
        if file == selection { return grade.lookLink }
        if let decision = decisions[file] { return decision.lookLink }
        guard isLibraryFileLoaded(file) else { return nil }
        return librarySlice.edits[LibraryPathKey.normalizedFilePath(file.path)]?.lookLink
    }

    /// Loaded files in the open project belonging to linked look group `id`.
    func linkedLookMembers(
        for id: UUID,
        excluding excluded: Set<URL> = [],
        styles: [UUID: Cube]? = nil,
        layerStyles: [String: Cube]? = nil
    ) -> [URL: Grade] {
        let matching = media.filter { !excluded.contains($0) && isLibraryFileLoaded($0) && lookLinkID(for: $0) == id }
        guard !matching.isEmpty else { return [:] }
        let resolvedStyles = styles ?? currentStyles
        let resolvedLayerStyles = layerStyles ?? importedLayerStyles
        var members: [URL: Grade] = [:]
        members.reserveCapacity(matching.count)
        for file in matching {
            members[file] = resolvedGrade(for: file, styles: resolvedStyles, layerStyles: resolvedLayerStyles)
        }
        return members
    }

    /// Writes extra linked-look changes produced during a single-file `grade` edit.
    func applyLinkedLookChanges(_ changes: [EditHistoryChange]) {
        let styles = currentStyles
        for change in changes {
            let decision = change.after.refreshingStyles(styles)
            decisions[change.media] = decision
            saveDecision(decision, for: change.media)
        }
        if let path = activeShotMatch?.reference.path, !path.isEmpty {
            let refURL = URL(fileURLWithPath: path).standardizedFileURL
            if changes.contains(where: { $0.media.standardizedFileURL == refURL }) {
                refreshActiveShotMatchStale()
            }
        }
    }

    /// Clears `lookLink` on returning files whose saved shared look differs from already-loaded members of the same
    /// group. Not a history step: it stops a returning file's next edit from overwriting the group.
    func unlinkStaleReturningLooks(for returning: [URL], excludingFromExisting excluded: Set<URL>? = nil) {
        let returningSet = Set(returning)
        guard !returningSet.isEmpty else { return }
        let candidates = returning.filter { isLibraryFileLoaded($0) && lookLinkID(for: $0) != nil }
        guard !candidates.isEmpty else { return }
        let exclude = excluded ?? returningSet
        let styles = currentStyles
        let layerStyles = importedLayerStyles
        let stale = LinkedLooks.staleReturningLinks(
            in: candidates,
            grade: { resolvedGrade(for: $0, styles: styles, layerStyles: layerStyles) },
            existingMembers: { id in
                linkedLookMembers(for: id, excluding: exclude, styles: styles, layerStyles: layerStyles)
            }
        )
        guard !stale.isEmpty else { return }
        var wroteAny = false
        for file in stale {
            let key = LibraryPathKey.normalizedFilePath(file.path)
            if file == selection {
                clearCurrentLookLink()
                if saveEnabled {
                    saveDecision(grade, for: file)
                } else {
                    librarySlice.edits[key]?.lookLink = nil
                }
                wroteAny = true
            } else if var decision = decisions[file] {
                decision.lookLink = nil
                decisions[file] = decision
                if saveEnabled {
                    saveDecision(decision, for: file)
                } else {
                    librarySlice.edits[key]?.lookLink = nil
                }
                wroteAny = true
            } else {
                var updated = resolvedGrade(for: file, styles: styles, layerStyles: layerStyles)
                updated.lookLink = nil
                if saveEnabled {
                    saveDecision(updated, for: file)
                } else {
                    librarySlice.edits[key]?.lookLink = nil
                }
                wroteAny = true
            }
        }
        if wroteAny {
            scheduleLibraryWrite(byPerson: false)
        }
    }

    /// Count of other loaded files in the open project sharing `file`'s linked look. Zero for a singleton group.
    func linkedLookOtherCount(for file: URL) -> Int {
        guard let id = lookLinkID(for: file) else { return 0 }
        var count = 0
        for other in media where other != file && lookLinkID(for: other) == id {
            count += 1
        }
        return count
    }

    /// True when `file` shares a linked look with at least one other file.
    func isLookLinked(_ file: URL) -> Bool {
        linkedLookOtherCount(for: file) > 0
    }

    /// Links the looks of `targets` (two or more files) using the look of `lead`, defaulting to the file on screen
    /// when selected or the first selected file in display order.
    func linkLooks(_ targets: Set<URL>, lead: URL? = nil, completion: (@MainActor (Int) -> Void)? = nil) {
        let ordered = orderedLinkTargets(targets, lead: lead)
        guard ordered.count >= 2 else { return }
        if saveEnabled {
            let unloaded = ordered.filter { !isLibraryFileLoaded($0) }
            if !unloaded.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.loadLibrarySlice(forFiles: unloaded)
                    self.commitLinkLooks(ordered.filter { self.isLibraryFileLoaded($0) }, completion: completion)
                }
                return
            }
        }
        commitLinkLooks(ordered, completion: completion)
    }

    private func orderedLinkTargets(_ targets: Set<URL>, lead: URL?) -> [URL] {
        var ordered = LibrarySelection.ordered(targets, shown: visibleMedia, library: media)
        let chosenLead = lead.flatMap { targets.contains($0) ? $0 : nil }
            ?? selection.flatMap { targets.contains($0) ? $0 : nil }
        if let chosenLead, let index = ordered.firstIndex(of: chosenLead), index > 0 {
            ordered.remove(at: index)
            ordered.insert(chosenLead, at: 0)
        }
        return ordered
    }

    private func commitLinkLooks(_ ordered: [URL], completion: (@MainActor (Int) -> Void)?) {
        guard ordered.count >= 2 else { return }
        let changes = LinkedLooks.linking(ordered) { resolvedGrade(for: $0) }
        guard !changes.isEmpty else {
            completion?(0)
            return
        }
        let grades = Dictionary(uniqueKeysWithValues: changes.map { ($0.media, $0.after) })
        applyGradeChanges(changes, grades: grades, label: "Link Look", scope: .styles, recordAutomation: false)
        reportWorkflowStatus("Linked look across \(ordered.count) files.")
        completion?(ordered.count)
    }

    /// Takes `targets` out of their linked look groups while keeping each file's current look unchanged.
    func unlinkLooks(_ targets: Set<URL>, completion: (@MainActor (Int) -> Void)? = nil) {
        let ordered = LibrarySelection.ordered(targets, shown: visibleMedia, library: media)
        guard !ordered.isEmpty else { return }
        if saveEnabled {
            let unloaded = ordered.filter { !isLibraryFileLoaded($0) }
            if !unloaded.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.loadLibrarySlice(forFiles: unloaded)
                    self.commitUnlinkLooks(ordered.filter { self.isLibraryFileLoaded($0) }, completion: completion)
                }
                return
            }
        }
        commitUnlinkLooks(ordered, completion: completion)
    }

    private func commitUnlinkLooks(_ ordered: [URL], completion: (@MainActor (Int) -> Void)?) {
        let linkedTargets = ordered.filter { lookLinkID(for: $0) != nil }
        guard !linkedTargets.isEmpty else {
            completion?(0)
            return
        }
        let changes = LinkedLooks.unlinking(linkedTargets) { resolvedGrade(for: $0) }
        guard !changes.isEmpty else {
            completion?(0)
            return
        }
        let grades = Dictionary(uniqueKeysWithValues: changes.map { ($0.media, $0.after) })
        applyGradeChanges(changes, grades: grades, label: "Unlink Look", scope: .styles, recordAutomation: false)
        let message = linkedTargets.count == 1
            ? "Unlinked look on \(mediaTitle(linkedTargets[0]))."
            : "Unlinked look on \(linkedTargets.count) files."
        reportWorkflowStatus(message)
        completion?(linkedTargets.count)
    }

    func commitMoments(_ moments: ClipMoments, for file: URL, label: String) {
        let grade = resolvedGrade(for: file)
        let before = clipMoments(for: file)
        let change = EditHistoryChange(media: file, before: grade, after: grade, beforeMoments: before, afterMoments: moments)
        applyGradeChanges([change], grades: [:], label: label, scope: .timeline, moments: [file: moments])
    }

    func applyLookToFolder() { applyStyle(to: Set(pictures)) }

    /// Non-destructively applies a single clicked Style Library look (or clears base looks when `look == nil`)
    /// onto `targets`, preserving each target's Local Masks, `autoMode`, `autoBias`, and `picture` (Plan 115 §2.2).
    func applySingleLook(_ look: Cube?, to targets: Set<URL>) {
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        let token = look.flatMap(styleToken)
        for url in targets where url != selection {
            let original = resolvedGrade(for: url)
            var decision = original
            let localMasks = decision.styleLayers.filter(\.isLocalMask)
            decision.look = nil
            decision.unresolvedCreativeStyle = nil
            decision.strength = 1
            if let look {
                if let token {
                    let baseLayer = StyleLayerDecision(
                        name: look.title,
                        styleKey: token,
                        strength: 1,
                        enabled: true,
                        mask: .whole
                    )
                    decision.styleLayers = [baseLayer] + localMasks
                    if look.kind != .stock {
                        decision.layerStyles[token] = look
                    }
                } else {
                    decision.look = look
                    decision.styleLayers = localMasks
                }
            } else {
                decision.styleLayers = localMasks
            }
            let change = EditHistoryChange(media: url, before: original, after: decision)
            if change.inferredScope != nil {
                changes.append(change)
                grades[url] = decision
            }
        }
        guard !changes.isEmpty else {
            status = look.map { "Selected files already use \($0.title)." } ?? "Selected files already have no base looks."
            return
        }
        let label = look.map { "Apply \($0.title) to Media" } ?? "Clear Base Looks on Media"
        applyGradeChanges(changes, grades: grades, label: label, scope: .styles)
        let noun = grades.count == 1 ? "file" : "files"
        status = look.map { "Applied \($0.title) to \(grades.count) \(noun)." }
            ?? "Cleared base looks on \(grades.count) \(noun)."
    }

    func applyStyle(to targets: Set<URL>) {
        // Bulk-apply goes through the same portable sanitization as Copy/Paste so it never stamps
        // this clip's mask analysis times, tracked segments, or static brush strokes onto other
        // files, and never promotes a local brush layer to a whole-frame grade (Plan 15 C2).
        let portableLayers = PortableEditRecipe.sanitizedStyleLayers(grade.styleLayers, copyingEdits: true)
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        for url in targets where url != selection {
            let original = resolvedGrade(for: url)
            var decision = original
            decision.look = grade.look
            decision.unresolvedCreativeStyle = grade.unresolvedCreativeStyle
            decision.strength = grade.strength
            decision.styleLayers = portableLayers
            decision.autoMode = grade.autoMode
            decision.autoBias = grade.autoBias
            decision.autoAdjustment = nil
            if copyStyleInput && GradeEngine.isVideo(url) {
                decision.input = grade.input
                decision.rendering = grade.rendering
                decision.technicalLook = grade.technicalLook
                decision.unresolvedTechnicalStyle = grade.unresolvedTechnicalStyle
            }
            changes.append(.init(media: url, before: original, after: decision))
            grades[url] = decision
        }
        applyGradeChanges(changes, grades: grades, label: "Apply Styles to Media", scope: .styles)
        status = "Applied the current style to \(grades.count) files."
    }

    func applySavedRecipe(_ recipe: PortableEditRecipe, groups: Set<RecipeGroup>, targets: Set<URL>,
                          autoFocusDepthForeground: Bool = false) async {
        do {
            let prepared = try recipe.prepared(groups: groups, availableStyles: importedLayerStyles)
            var changes: [EditHistoryChange] = []
            var grades: [URL: Grade] = [:]
            for url in targets {
                let original = resolvedGrade(for: url)
                var next = prepared.applying(to: original, isVideo: GradeEngine.isVideo(url))
                if autoFocusDepthForeground, next.picture.depth?.blur.focusMode == .point {
                    next.picture.depth?.blur.focusMode = .autoForeground
                    next.picture.depth?.blur.focusPoint = nil
                }
                if prepared.runsAutoFrame { next = try await GradeEngine().autoFramed(next, source: url) }
                changes.append(.init(media: url, before: original, after: next))
                grades[url] = next
            }
            for change in changes {
                guard media.contains(change.media),
                      EditHistoryChange(media: change.media, before: change.before,
                                        after: resolvedGrade(for: change.media)).inferredScope == nil else {
                    throw LuttyError.message("A file changed while the recipe was running, so nothing was changed. Try again.")
                }
            }
            applyGradeChanges(changes, grades: grades, label: "Apply " + recipe.name, scope: .batch)
            succeeded(doing: "apply the recipe")
            status = "Applied \(recipe.name) to \(grades.count) files."
            if tutorials.includesTutorialSamples(targets) { tutorials.perform(.apply) }
        } catch {
            report(error, doing: "apply the recipe", unaffected: "No file was changed.")
        }
    }

    /// Shows and speaks the result of one command. Progress lines, which end in "…", are shown only.
    func reportWorkflowStatus(_ message: String) {
        status = message
        if !message.hasSuffix("…") { luttyAnnounce(message) }
    }

    func runAutomation(
        _ workflow: AutomationWorkflow,
        on urls: [URL],
        purpose: AutomationRunPurpose,
        objectMaskHandling: BatchObjectMaskHandling? = nil
    ) {
        guard !urls.isEmpty, !automation.running, automation.canEdit else { return }
        guard whenCameraTagsKnown(urls, { [weak self] in
            self?.runAutomation(workflow, on: urls, purpose: purpose, objectMaskHandling: objectMaskHandling)
        })
        else { return }
        if saveEnabled {
            let unloadedRefs = unloadedShotMatchReferences(for: workflow)
            if !unloadedRefs.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.loadLibrarySlice(forFiles: unloadedRefs)
                    let loadedAny = unloadedRefs.contains {
                        self.loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath($0.path))
                    }
                    if loadedAny {
                        self.runAutomation(workflow, on: urls, purpose: purpose, objectMaskHandling: objectMaskHandling)
                    } else {
                        self.runAutomationPrepared(workflow, on: urls, purpose: purpose, objectMaskHandling: objectMaskHandling)
                    }
                }
                return
            }
        }
        runAutomationPrepared(workflow, on: urls, purpose: purpose, objectMaskHandling: objectMaskHandling)
    }

    private func runAutomationPrepared(
        _ workflow: AutomationWorkflow,
        on rawURLs: [URL],
        purpose: AutomationRunPurpose,
        objectMaskHandling: BatchObjectMaskHandling? = nil
    ) {
        var seenURLs: Set<String> = []
        let urls = rawURLs.filter { seenURLs.insert($0.standardizedFileURL.path).inserted }
        guard !urls.isEmpty, !automation.running, automation.canEdit else { return }
        let usesMoments = workflow.hasMomentSteps
        let usesEnhance = workflow.allSteps.contains { $0.enhance != nil }
        let checkSourceRevisions = (usesMoments || usesEnhance || workflow.hasRetouchSteps) && purpose == .apply
        let originals = urls.map {
            ($0, resolvedGrade(for: $0), usesMoments ? clipMoments(for: $0) : ClipMoments(),
             usesEnhance ? enhanceDeclined(for: $0) : [], self.workflow.mark(for: $0))
        }
        let savedPlaceNames = placeNames.savedNames
        let styles = importedLayerStyles
        let refGradeLookup = shotMatchReferenceGrades(for: workflow)
        let monitor = jobs
        let job = monitor.start(workflow.name, kind: .automation)
        monitor.update(job, completed: 0, total: originals.count)
        automation.startRun()
        let work = Task.detached(priority: .userInitiated) {
            let prepared = try workflow.prepared(availableStyles: styles)
            var assessments: [AutomationRunItem] = []
            var grades: [URL: Grade] = [:]
            var moments: [URL: ClipMoments] = [:]
            var skippedMoments = 0
            var warnedFiles = 0
            /// A file's line in the results, with anything its replay couldn't do as recorded.
            func note(_ text: String?, _ warnings: [String]) -> String? {
                if !warnings.isEmpty { warnedFiles += 1 }
                let parts = [text].compactMap { $0 } + warnings
                return parts.isEmpty ? nil : parts.joined(separator: " · ")
            }
            var sourceRevisions: [URL: UnifyFileFingerprint] = [:]
            var filteredOutURLs: Set<URL> = []
            var audioMatchEligibleURLs: [URL] = []

            let graphContexts: [URL: WorkflowMediaContext]
            if workflow.hasGraph {
                let contextInputs = originals.map { (url: $0.0, grade: $0.1, moments: $0.2, mark: $0.4) }
                graphContexts = await WorkflowMediaContext.inspectBatch(
                    contextInputs,
                    savedPlaceNames: savedPlaceNames,
                    namedLibraryFilters: [:],
                    facts: workflow.effectiveGraph.requiredFacts
                )
            } else {
                graphContexts = [:]
            }

            let interval = max(1, originals.count / 100)
            for (offset, entry) in originals.enumerated() {
                try Task.checkCancellation()
                let (url, grade, originalMoments, declines, mark) = entry
                do {
                    let sourceFile = url.mediaFile
                    guard try sourceFile.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                          FileManager.default.isReadableFile(atPath: sourceFile.path) else {
                        throw LuttyError.message("The source file is missing or unreadable.")
                    }
                    if checkSourceRevisions {
                        guard let revision = UnifyFileFingerprint.resolved(url) else {
                            throw LuttyError.message("The source file is missing or unreadable.")
                        }
                        sourceRevisions[url] = revision
                    }
                    let video = GradeEngine.isVideo(url)
                    if !workflow.hasBranchingGraph {
                        guard video || !workflow.requiresVideo else {
                            throw LuttyError.message("This workflow requires video.")
                        }
                    }
                    if workflow.hasGraph {
                        let context = graphContexts[url] ?? WorkflowMediaContext(
                            url: url,
                            grade: grade,
                            moments: originalMoments,
                            mark: mark,
                            namedLibraryFilters: [:]
                        )
                        var sourceDuration: Double? = nil
                        var exactSourceDuration: CMTime? = nil
                        if workflow.requiresSourceDuration && video {
                            if workflow.requiresExactSourceDuration {
                                let exact = try await GradeEngine.videoDuration(url)
                                exactSourceDuration = exact
                                sourceDuration = exact.seconds
                            } else {
                                sourceDuration = try await GradeEngine.videoInfo(url).duration
                            }
                        }
                        let result = try await prepared.applyGraph(
                            to: context,
                            sourceDuration: sourceDuration,
                            exactSourceDuration: exactSourceDuration,
                            enhanceDeclined: declines,
                            referenceGrade: refGradeLookup
                        )
                        if result.filteredOut {
                            filteredOutURLs.insert(url)
                            assessments.append(.init(id: url, error: nil, filteredOut: true, routeSummary: "Filtered out"))
                        } else {
                            var nextGrade = result.grade
                            if let objectMaskHandling {
                                Workspace.applyBatchObjectMaskHandling(
                                    objectMaskHandling,
                                    to: &nextGrade.styleLayers,
                                    originalLayers: grade.styleLayers
                                )
                            }
                            grades[url] = nextGrade
                            moments[url] = result.moments
                            skippedMoments += result.skippedMomentOperations
                            if result.trace.ranEnabledAudioMatch {
                                audioMatchEligibleURLs.append(url)
                            }
                            let branchNotes: [String] = result.trace.nodeTraces.compactMap { trace in
                                guard !trace.bypassed, let port = trace.chosenPort else { return nil }
                                switch port {
                                case .trueBranch: return "\(trace.title): True"
                                case .falseBranch: return "\(trace.title): False"
                                case .elseBranch: return "\(trace.title): Else"
                                case .route(let idx):
                                    let observed = trace.evaluation?.observedValue ?? "Case \(idx + 1)"
                                    return "\(trace.title): \(observed)"
                                case .out, .in:
                                    return nil
                                }
                            }
                            let baseRouteSummary = branchNotes.isEmpty ? "Completed" : branchNotes.joined(separator: " → ")
                            var routeSummary = baseRouteSummary
                            if purpose == .preview && workflow.hasObjectSmartMasks {
                                let objectNote = objectMaskHandling?.previewNote ?? "Object mask is specific to source framing"
                                routeSummary = branchNotes.isEmpty ? objectNote : "\(baseRouteSummary) · \(objectNote)"
                            }
                            let scheduledExports = result.scheduledExports.map(\.target.presetID)
                            assessments.append(.init(
                                id: url,
                                error: nil,
                                filteredOut: false,
                                routeSummary: note(routeSummary, result.warnings),
                                scheduledExports: scheduledExports
                            ))
                        }
                    } else if usesMoments {
                        let duration = workflow.requiresSourceDuration && video ? try await GradeEngine.videoDuration(url) : nil
                        let result = try await prepared.apply(to: grade, moments: originalMoments, source: url,
                                                              sourceDuration: duration, enhanceDeclined: declines,
                                                              referenceGrade: refGradeLookup)
                        var nextGrade = result.grade
                        if let objectMaskHandling {
                            Workspace.applyBatchObjectMaskHandling(
                                objectMaskHandling,
                                to: &nextGrade.styleLayers,
                                originalLayers: grade.styleLayers
                            )
                        }
                        grades[url] = nextGrade
                        moments[url] = result.moments
                        skippedMoments += result.skippedMomentOperations
                        let previewNote: String? = (purpose == .preview && workflow.hasObjectSmartMasks)
                            ? (objectMaskHandling?.previewNote ?? "Object mask is specific to source framing")
                            : nil
                        assessments.append(.init(id: url, error: nil, routeSummary: note(previewNote, result.warnings)))
                    } else {
                        let duration = workflow.requiresSourceDuration && video ? try await GradeEngine.videoInfo(url).duration : nil
                        let result = try await prepared.applyReportingWarnings(to: grade, source: url, sourceDuration: duration,
                                                                               enhanceDeclined: declines,
                                                                               referenceGrade: refGradeLookup)
                        var nextGrade = result.grade
                        if let objectMaskHandling {
                            Workspace.applyBatchObjectMaskHandling(
                                objectMaskHandling,
                                to: &nextGrade.styleLayers,
                                originalLayers: grade.styleLayers
                            )
                        }
                        grades[url] = nextGrade
                        let previewNote: String? = (purpose == .preview && workflow.hasObjectSmartMasks)
                            ? (objectMaskHandling?.previewNote ?? "Object mask is specific to source framing")
                            : nil
                        assessments.append(.init(id: url, error: nil, routeSummary: note(previewNote, result.warnings)))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    assessments.append(.init(id: url, error: FailureText.plainReason(for: error)))
                }
                let done = offset + 1
                if done == originals.count || done % interval == 0 {
                    await monitor.update(job, completed: done, total: originals.count)
                }
            }
            // Set-level Match Audio steps replay their recorded audio settings across the files; nothing is measured.
            if workflow.hasGraph {
                if !audioMatchEligibleURLs.isEmpty {
                    try Workspace.applyAudioMatchSteps(workflow, to: &grades, orderedURLs: audioMatchEligibleURLs,
                                                       assessments: &assessments, purpose: purpose)
                }
            } else {
                try Workspace.applyAudioMatchSteps(workflow, to: &grades, orderedURLs: urls, assessments: &assessments,
                                                   purpose: purpose)
            }
            return (items: assessments, grades: grades, moments: moments,
                    skippedMoments: skippedMoments, warnedFiles: warnedFiles, sourceRevisions: sourceRevisions,
                    filteredOutURLs: filteredOutURLs)
        }
        monitor.setCancellation(job) { work.cancel() }
        Task { [weak self] in
            guard let self else { return }
            do {
                let evaluated = try await work.value
                var (items, grades) = (evaluated.items, evaluated.grades)
                let (moments, skippedMoments) = (evaluated.moments, evaluated.skippedMoments)
                let filteredOutCount = evaluated.filteredOutURLs.count
                if work.isCancelled { throw CancellationError() }
                var committedEditChanges = false
                if purpose == .apply {
                    let currentMedia = Set(self.media)
                    var changes: [EditHistoryChange] = []
                    var changedGrades: [URL: Grade] = [:]
                    var changedMoments: [URL: ClipMoments] = [:]
                    for (index, entry) in originals.enumerated() {
                        let (url, original, originalMoments, declines, _) = entry
                        guard var next = grades[url] else { continue }
                        let current = self.resolvedGrade(for: url)
                        guard currentMedia.contains(url),
                              !checkSourceRevisions || UnifyFileFingerprint.resolved(url) == evaluated.sourceRevisions[url],
                              EditHistoryChange(media: url, before: original, after: current).inferredScope == nil,
                              !usesMoments || self.clipMoments(for: url) == originalMoments,
                              !usesEnhance || self.enhanceDeclined(for: url) == declines else {
                            grades[url] = nil
                            items[index] = .init(id: url, error: "The file changed while the workflow was running.")
                            continue
                        }
                        if next.input == current.input, next.autoMode == current.autoMode,
                           next.technicalLook?.id == current.technicalLook?.id,
                           next.geometry.rawLensCorrection == current.geometry.rawLensCorrection,
                           next.retouch == current.retouch,
                           next.retouchOperations == current.retouchOperations {
                            next.autoAdjustment = current.autoAdjustment
                        }
                        grades[url] = next
                        let afterMoments = moments[url] ?? originalMoments
                        if EditHistoryChange(media: url, before: current, after: next).inferredScope != nil {
                            changedGrades[url] = next
                        }
                        if afterMoments != originalMoments { changedMoments[url] = afterMoments }
                        changes.append(.init(media: url, before: current, after: next,
                                             beforeMoments: originalMoments, afterMoments: afterMoments))
                    }
                    let failedAfterValidation = items.count(where: { $0.error != nil })
                    if failedAfterValidation == 0 && grades.count + filteredOutCount == originals.count && !grades.isEmpty {
                        if workflow.allSteps.contains(where: { $0.momentsAction != nil }) {
                            self.moments.loadWarmCache(for: urls, forceReload: true)
                        }
                        if !changedGrades.isEmpty || !changedMoments.isEmpty {
                            committedEditChanges = true
                            let oldTimeline = self.grade.timeline
                            let oldTime = oldTimeline.sourceTime(at: self.playhead, sourceDuration: self.sourceDuration)
                            self.applyGradeChanges(changes, grades: changedGrades, label: "Apply " + workflow.name,
                                                   scope: .batch, moments: changedMoments)
                            if let selected = self.selection, changedGrades[selected] != nil,
                               self.isVideo, oldTimeline.withoutShotVolumes != self.grade.timeline.withoutShotVolumes {
                                let time = oldTime.flatMap {
                                    self.grade.timeline.editedTime(forSourceTime: $0, sourceDuration: self.sourceDuration)
                                }
                                self.reloadTimeline(selected, at: time ?? self.playhead)
                            }
                        }
                    }
                }
                let total = urls.count
                let failedCount = items.count(where: { $0.error != nil })
                let routedExportCount = items.reduce(0) { $0 + $1.scheduledExports.count }
                var message: String
                var failed: Bool
                if purpose == .apply {
                    // Apply is all or nothing, so one Undo always restores every file.
                    failed = failedCount > 0 || (grades.count + filteredOutCount != total)
                    let refused = total - grades.count - filteredOutCount
                    let exportSuffix = routedExportCount > 0
                        ? " (routed \(routedExportCount) export \(routedExportCount == 1 ? "target" : "targets"))"
                        : ""
                    if failed {
                        message = "Nothing was changed: \(refused) of \(total) \(total == 1 ? "file" : "files") can’t run this "
                            + "workflow. Deselect \(refused == 1 ? "it" : "them") and apply again."
                    } else if grades.isEmpty {
                        message = "No files modified: all \(total) \(total == 1 ? "file was" : "files were") filtered out by \(workflow.name)."
                    } else if !committedEditChanges {
                        if routedExportCount > 0 {
                            message = "Evaluated \(workflow.name) across \(total) \(total == 1 ? "file" : "files") "
                                + "(no edit changes; routed \(routedExportCount) export \(routedExportCount == 1 ? "target" : "targets") for Batch Export/CLI)."
                        } else {
                            message = "Evaluated \(workflow.name) across \(total) \(total == 1 ? "file" : "files") (no edit changes)."
                        }
                    } else if filteredOutCount > 0 {
                        message = "Applied \(workflow.name) to \(grades.count) of \(total) \(total == 1 ? "file" : "files") "
                            + "(\(filteredOutCount) filtered out)\(exportSuffix). Undo restores \(grades.count == 1 ? "it" : "them all")."
                    } else {
                        message = "Applied \(workflow.name) to \(total) \(total == 1 ? "file" : "files")\(exportSuffix). "
                            + "Undo restores \(total == 1 ? "it" : "them all")."
                    }
                } else {
                    failed = grades.isEmpty && filteredOutCount == 0
                    let failedSuffix = failedCount > 0 ? ", \(failedCount) failed" : ""
                    if filteredOutCount > 0 {
                        message = "\(grades.count) of \(total) \(total == 1 ? "file" : "files") matched "
                            + "(\(filteredOutCount) filtered out\(failedSuffix)). Nothing was changed."
                    } else if failedCount > 0 {
                        message = "\(grades.count) of \(total) \(total == 1 ? "file" : "files") can run this workflow "
                            + "(\(failedCount) failed). Nothing was changed."
                    } else {
                        message = "\(grades.count) of \(total) \(total == 1 ? "file" : "files") can run this workflow. "
                            + "Nothing was changed."
                    }
                }
                // The app no longer applies a workflow at export time: Batch applies it, then exports committed
                // edits. The CLI's `export batch --workflow` keeps its headless pipeline.
                if usesMoments, !failed {
                    if purpose == .preview {
                        message += " Previewed \(workflow.momentStepCount) moment steps. Apply the workflow to save them."
                    }
                }
                if skippedMoments > 0 { message += " Skipped \(skippedMoments) moment operations." }
                if evaluated.warnedFiles > 0, !failed {
                    message += " Shot Match used the recorded match for \(evaluated.warnedFiles) "
                        + "\(evaluated.warnedFiles == 1 ? "file" : "files"). See Results."
                }
                self.automation.endRun(items, message: message)
                if failed {
                    self.report(FailureText(doing: "run the workflow", reason: message), job: job)
                } else {
                    monitor.finish(job, detail: message)
                    self.succeeded(doing: "run the workflow")
                }
                // Workflows' Apply ▸ Selection finishes the Workflows tutorial; Batch's Apply with a workflow is
                // the Batch tutorial's Apply step. Each is a no-op unless it is the step the tutorial expects.
                if purpose == .apply, !failed, self.tutorials.includesTutorialSamples(urls) {
                    self.tutorials.perform(.apply)
                    self.tutorials.perform(.runWorkflow)
                }
            } catch is CancellationError {
                self.automation.endRun([], message: "Workflow cancelled.")
                monitor.finish(job, state: .cancelled)
            } catch {
                let failure = FailureText(doing: "run the workflow", unaffected: "No file was changed.", error: error)
                self.automation.endRun([], message: failure.text)
                self.report(failure, job: job)
            }
        }
    }
}
