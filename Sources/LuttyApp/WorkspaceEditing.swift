import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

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
        if selectedTextOverlay == id {
            selectedTextOverlay = next.textOverlays.isEmpty ? nil :
                next.textOverlays[min(index, next.textOverlays.count - 1)].id
        }
    }

    func resetCurrentEdits() {
        guard let source = selection else { return }
        let originalTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) ?? playhead
        let wasEditedTimeline = grade.timeline.hasEdits
        let wasCropping = cropEditing
        cancelCrop()
        var reset = Grade()
        reset.input = PreviewMedia.defaultInput(
            for: source,
            inherited: inheritedInput(for: source)
        )
        reset.autoMode = .off
        reset.layerStyles = importedLayerStyles
        reset.timeline.rippleDelete = rippleDelete
        cancelStylePreview()
        selectedStyleLayer = nil
        selectedTextOverlay = nil
        selectedTimelineSegment = nil
        styleBrush.enabled = false
        edit("Reset Edits", scope: .media, grade: reset, resetCuts: true)
        if wasEditedTimeline, isVideo { reloadTimeline(source, at: originalTime) }
        if wasCropping { beginCrop() }
    }

    func openHistory() {
        showEditHistory = true
    }

    func addTextOverlay(_ preset: TextPreset) {
        guard selection != nil else { return }
        var overlay = preset.overlay()
        if preset.kind == .title, isVideo, duration > 0 {
            let start = min(playhead, max(0, duration - 0.05))
            overlay.start = start
            overlay.end = min(duration, start + 3)
        }
        var next = grade
        next.textOverlays.append(overlay)
        edit("Add " + preset.kind.title, scope: .text, grade: next)
        selectedTextOverlay = overlay.id
    }

    func edit(_ label: String, scope: EditScope, grade next: Grade, resetCuts: Bool = false) {
        editIntent = (label, scope, resetCuts)
        grade = next
        editIntent = nil
    }

    var currentEditScope: EditScope? {
        switch page {
        case .media: .media
        case .looks: .styles
        case .picture: .picture
        case .audio: .audio
        case .text: .text
        case .batch: .batch
        default: nil
        }
    }

    /// What Undo and Redo change on the current tab: the reel on Unify, the selected media's edits elsewhere.
    /// The rail arrows, the Edit menu and the keyboard shortcuts all route through this.
    var historyDocument: HistoryDocument { page.surface.historyDocument }

    /// Undo or redo on the current tab's history. The labelled history browser still applies edits explicitly.
    func performHistory(_ direction: EditDirection) {
        switch historyDocument {
        case .reel:
            if direction == .undo { unify.undo() } else { unify.redo() }
        case .edits:
            applyHistory(direction)
        }
    }

    func applyHistory(_ direction: EditDirection, scope: EditScope? = nil, through target: UUID? = nil) {
        if direction == .undo, scope == nil, target == nil, revertAutoFrameSuggestion() { return }
        let resumeCrop = cropEditing
        if resumeCrop { finishCrop() }
        defer { if resumeCrop, page == .picture { beginCrop() } }
        var history = editHistory
        guard let application = history.perform(direction, scope: scope, through: target, current: { [self] url in
            resolvedGrade(for: url)
        }) else { return }
        editHistory = history
        if let target = automation.recordingAsset, let after = application.grades[target] {
            automation.capture(asset: target, before: resolvedGrade(for: target), after: after,
                               title: direction.title + " Edit", mergeKey: nil)
        }
        let currentSelection = selection
        let originalTimeline = grade.timeline
        let originalTime = originalTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        applyingEditHistory = true
        defer { applyingEditHistory = false }
        let styles = currentStyles
        for (url, recorded) in application.grades {
            // History holds looks as they were parsed then; a style file reloaded since renders its current revision.
            let decision = recorded.refreshingStyles(styles)
            decisions[url] = decision
            if url == currentSelection {
                grade = decision
                repairEditSelection()
            } else {
                saveDecision(decision, for: url)
            }
        }
        if let currentSelection, application.grades[currentSelection] != nil,
           isVideo, grade.timeline != originalTimeline {
            let time = originalTime.flatMap { grade.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration) }
            reloadTimeline(currentSelection, at: time ?? playhead)
        } else if application.grades.count == 1, let target = application.grades.keys.first,
                  target != currentSelection, media.contains(target) {
            select(target)
        }
        scheduleLibraryWrite()
        status = direction == .undo ? "Edit undone." : "Edit redone."
    }

    private func repairEditSelection() {
        if !grade.styleLayers.contains(where: { $0.id == selectedStyleLayer }) {
            selectedStyleLayer = nil
            styleBrush.enabled = false
        }
        if !grade.textOverlays.contains(where: { $0.id == selectedTextOverlay }) { selectedTextOverlay = nil }
        if !timelineSegments.contains(where: { $0.id == selectedTimelineSegment }) { selectedTimelineSegment = nil }
    }

    func applyGradeChanges(_ changes: [EditHistoryChange], grades: [URL: Grade], label: String, scope: EditScope) {
        guard editHistory.record(changes, label: label, scope: scope) else { return }
        if let target = automation.recordingAsset, let change = changes.first(where: { $0.media == target }) {
            automation.capture(asset: target, before: change.before, after: change.after, title: label, mergeKey: nil)
        }
        applyingEditHistory = true
        defer { applyingEditHistory = false }
        let styles = currentStyles
        for (url, prepared) in grades {
            let decision = prepared.refreshingStyles(styles)
            decisions[url] = decision
            if url == selection {
                grade = decision
                repairEditSelection()
            } else {
                saveDecision(decision, for: url)
            }
        }
        scheduleLibraryWrite()
    }

    func applyLookToFolder() { applyStyle(to: Set(media)) }

    func applyStyle(to targets: Set<URL>) {
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        for url in targets where url != selection {
            let original = resolvedGrade(for: url)
            var decision = original
            decision.look = grade.look
            decision.unresolvedCreativeStyle = grade.unresolvedCreativeStyle
            decision.strength = grade.strength
            decision.styleLayers = grade.styleLayers
            decision.autoMode = grade.autoMode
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

    func applySavedRecipe(_ recipe: PortableEditRecipe, groups: Set<RecipeGroup>, targets: Set<URL>) async {
        do {
            let prepared = try recipe.prepared(groups: groups, availableStyles: importedLayerStyles)
            var changes: [EditHistoryChange] = []
            var grades: [URL: Grade] = [:]
            for url in targets {
                let original = resolvedGrade(for: url)
                var next = prepared.applying(to: original)
                if prepared.runsAutoFrame { next = try await GradeEngine().autoFramed(next, source: url) }
                changes.append(.init(media: url, before: original, after: next))
                grades[url] = next
            }
            for change in changes {
                guard media.contains(change.media),
                      EditHistoryChange(media: change.media, before: change.before,
                                        after: resolvedGrade(for: change.media)).inferredScope == nil else {
                    throw LuttyError.message("An asset changed while the recipe was running.")
                }
            }
            applyGradeChanges(changes, grades: grades, label: "Apply " + recipe.name, scope: .batch)
            status = "Applied \(recipe.name) to \(grades.count) files."
        } catch {
            status = error.localizedDescription
        }
    }

    func reportWorkflowStatus(_ message: String) { status = message }

    func runAutomation(_ workflow: AutomationWorkflow, on urls: [URL], purpose: AutomationRunPurpose) {
        guard !urls.isEmpty, !automation.running, automation.canEdit else { return }
        guard whenCameraTagsKnown(urls, { [weak self] in self?.runAutomation(workflow, on: urls, purpose: purpose) })
        else { return }
        let originals = urls.map { ($0, resolvedGrade(for: $0)) }
        let styles = importedLayerStyles
        let preset = batchTarget
        let custom = batchCustomExport
        let monitor = jobs
        let job = monitor.start(workflow.name, kind: .automation)
        monitor.update(job, completed: 0, total: originals.count)
        automation.startRun()
        let work = Task.detached(priority: .userInitiated) {
            let prepared = try workflow.prepared(availableStyles: styles)
            var assessments: [AutomationRunItem] = []
            var grades: [URL: Grade] = [:]
            let interval = max(1, originals.count / 100)
            for (offset, entry) in originals.enumerated() {
                try Task.checkCancellation()
                let (url, grade) = entry
                do {
                    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                          FileManager.default.isReadableFile(atPath: url.path) else {
                        throw LuttyError.message("The source file is missing or unreadable.")
                    }
                    let video = GradeEngine.isVideo(url)
                    if purpose == .export || purpose == .batchPreview {
                        let settings = preset == .custom ? custom.settings(video: video) : [:]
                        guard try !ProductionExport.outputExtensions(source: url, preset: preset.rawValue, settings: settings).isEmpty else {
                            throw LuttyError.message("The Batch export preset does not support this asset.")
                        }
                    }
                    let duration: Double? = if workflow.requiresSourceDuration && video {
                        try await GradeEngine.videoInfo(url).duration
                    } else { nil }
                    grades[url] = try await prepared.apply(to: grade, source: url, sourceDuration: duration)
                    assessments.append(.init(id: url, error: nil))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    assessments.append(.init(id: url, error: error.localizedDescription))
                }
                let done = offset + 1
                if done == originals.count || done % interval == 0 {
                    await monitor.update(job, completed: done, total: originals.count)
                }
            }
            return (assessments, grades)
        }
        monitor.setCancellation(job) { work.cancel() }
        Task { [weak self] in
            guard let self else { return }
            do {
                var (items, grades) = try await work.value
                if work.isCancelled { throw CancellationError() }
                if purpose == .apply {
                    let currentMedia = Set(self.media)
                    var changes: [EditHistoryChange] = []
                    for (index, entry) in originals.enumerated() {
                        let (url, original) = entry
                        guard var next = grades[url] else { continue }
                        let current = self.resolvedGrade(for: url)
                        guard currentMedia.contains(url),
                              EditHistoryChange(media: url, before: original, after: current).inferredScope == nil else {
                            grades[url] = nil
                            items[index] = .init(id: url, error: "The asset changed while the workflow was running.")
                            continue
                        }
                        if next.input == current.input, next.autoMode == current.autoMode,
                           next.technicalLook?.id == current.technicalLook?.id {
                            next.autoAdjustment = current.autoAdjustment
                        }
                        grades[url] = next
                        changes.append(.init(media: url, before: current, after: next))
                    }
                    if grades.count == originals.count {
                        let oldTimeline = self.grade.timeline
                        let oldTime = oldTimeline.sourceTime(at: self.playhead, sourceDuration: self.sourceDuration)
                        self.applyGradeChanges(changes, grades: grades, label: "Apply " + workflow.name, scope: .batch)
                        if let selected = self.selection, grades[selected] != nil,
                           self.isVideo, oldTimeline != self.grade.timeline {
                            let time = oldTime.flatMap {
                                self.grade.timeline.editedTime(forSourceTime: $0, sourceDuration: self.sourceDuration)
                            }
                            self.reloadTimeline(selected, at: time ?? self.playhead)
                        }
                    }
                }
                var message = "\(grades.count) of \(urls.count) assets can run this workflow."
                var failed = grades.isEmpty
                if purpose == .apply {
                    failed = grades.count != urls.count
                    message = failed ? "Choose compatible assets to apply this workflow." :
                        "Applied workflow to \(grades.count) assets."
                }
                if purpose == .export, !grades.isEmpty {
                    let eligible = urls.filter { grades[$0] != nil }
                    let count = self.exportJobs.count
                    failed = !self.enqueueExports(eligible, preset: preset, aspect: .keep,
                        location: [.highDefImage, .highDefVideo].contains(preset), batch: true,
                        workflowGrades: grades, workflowExportSettings: custom)
                    message = failed ? self.status : "Queued \(self.exportJobs.count - count) exports using \(workflow.name)."
                }
                self.automation.endRun(items, message: message)
                monitor.finish(job, state: failed ? .failed : .completed, detail: message)
            } catch is CancellationError {
                self.automation.endRun([], message: "Workflow cancelled.")
                monitor.finish(job, state: .cancelled)
            } catch {
                self.automation.endRun([], message: error.localizedDescription)
                monitor.finish(job, state: .failed, detail: error.localizedDescription)
            }
        }
    }
}
