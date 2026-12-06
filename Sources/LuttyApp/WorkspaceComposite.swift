import Combine
import Foundation
import LuttyCore
import SwiftUI

/// Clean Workspace bridge for Record › Composite (Plan 80 Stage 1):
/// connects `LibrarySnapshot.compositeProjects`, per-file saved edit lookup (`CompositeSourceEditOverrides`),
/// and Composite keyboard actions without bloating `Workspace.swift`.
@MainActor
extension Workspace {
    /// Connects `RecordWorkspace.composite` to Workspace's saved edits and library snapshot persistence.
    func configureCompositeBridge(_ recordWorkspace: RecordWorkspace) {
        let composite = recordWorkspace.composite
        composite.sourceEditsProvider = { [weak self, weak composite] sources in
            guard let self else { return [:] }
            return self.compositeSourceEdits(for: sources, composite: composite)
        }
        composite.onProjectChanged = { [weak self] project in
            self?.persistCompositeProject(project)
        }
        composite.onAutomationStep = { [weak self] step in
            self?.automation.captureComposite(step)
        }
        composite.onCameraMomentsExtracted = { [weak self] cameraURL, extracted in
            guard let self, !extracted.moments.isEmpty else { return }
            let standardized = cameraURL.standardizedFileURL
            let key = LibraryPathKey.normalizedFilePath(standardized.path)
            if self.saveEnabled, !self.loadedLibraryFiles.contains(key) {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.loadLibrarySlice(forFiles: [standardized])
                    var merged = self.clipMoments(for: standardized)
                    for moment in extracted.moments {
                        try? merged.upsert(moment)
                    }
                    self.saveMoments(merged, for: standardized)
                    self.scheduleLibraryWrite()
                }
            } else {
                var merged = self.clipMoments(for: standardized)
                for moment in extracted.moments {
                    try? merged.upsert(moment)
                }
                self.saveMoments(merged, for: standardized)
                self.scheduleLibraryWrite()
            }
        }
        recordWorkspace.onCaptureStarting = { [weak self] in
            guard let self else { return }
            if self.playing {
                self.stopTransport()
                self.invalidateNavigation()
            }
        }
        var previousRecordSection = recordWorkspace.section
        recordSectionObserver = Publishers.CombineLatest3(
            recordWorkspace.$section,
            recordWorkspace.$phase,
            recordWorkspace.$sessionTakeMediaURLs
        )
        .removeDuplicates { lhs, rhs in lhs.0 == rhs.0 && lhs.1 == rhs.1 && lhs.2 == rhs.2 }
        .dropFirst()
        .sink { [weak self, weak composite] section, _, _ in
            if section == .composite && previousRecordSection != .composite {
                self?.dismissCompositeReturnBanner()
                composite?.refreshSourceEditsAndInvalidateIfNeeded()
            }
            previousRecordSection = section
            self?.objectWillChange.send()
        }
        let attachmentChanges = Publishers.Merge4(
            recordWorkspace.$background.removeDuplicates().dropFirst().map { _ in () },
            recordWorkspace.$content1.removeDuplicates().dropFirst().map { _ in () },
            recordWorkspace.$content2.removeDuplicates().dropFirst().map { _ in () },
            recordWorkspace.$activeLayout
                .map { layout -> [String] in
                    (layout.customParts ?? []).compactMap { part in
                        if case let .image(path, _) = part.content { return path }
                        return nil
                    }
                }
                .removeDuplicates()
                .dropFirst()
                .map { _ in () }
        )
        let compositeSourceCountChanges = composite.$project
            .map { $0.sources.count }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
        recordStatusObserver = Publishers.Merge(attachmentChanges, compositeSourceCountChanges)
            .sink { [weak self] _ in
                guard let self, self.page == .record, self.columnRegions.selectorCollapsed else { return }
                self.objectWillChange.send()
            }
        if let saved = libraryGlobal.compositeProjects?.first {
            let sourceURLs = compositeSourceURLs(from: [saved])
            if !sourceURLs.isEmpty {
                prefetchLibraryFiles(sourceURLs) { [weak composite] in
                    composite?.replan(notifyPersistence: false)
                }
            }
            composite.loadSavedProject(saved)
        }
    }

    /// Replays `workflow`'s Composite steps onto `record.composite` as one undoable step (or previews them).
    func runCompositeAutomation(_ workflow: AutomationWorkflow, purpose: AutomationRunPurpose) {
        guard workflow.hasCompositeSteps, automation.canEdit, !automation.running else { return }
        let composite = record.composite
        let result: CompositeProject
        do {
            result = try workflow.applyingComposite(to: composite.project)
        } catch {
            automation.note(error.localizedDescription)
            reportWorkflowStatus(error.localizedDescription)
            return
        }
        let stepCount = workflow.composite.count
        let summary = "\(result.scenes.count) \(result.scenes.count == 1 ? "scene" : "scenes"), \(result.output.width)×\(result.output.height)"
        guard purpose == .apply else {
            let message = "“\(workflow.name)” replays \(stepCount) Composite \(stepCount == 1 ? "step" : "steps") (\(summary)). Nothing was changed."
            automation.note(message)
            reportWorkflowStatus(message)
            return
        }
        composite.replay(result, label: "Apply \(workflow.name)")
        let message = "Applied “\(workflow.name)” to Composite (\(summary))."
        automation.note(message)
        reportWorkflowStatus(message)
    }

    /// Loads persisted Composite projects from `libraryGlobal` once `loadLibrary()` finishes.
    func restoreCompositeProjectsFromLibrary() {
        guard let saved = libraryGlobal.compositeProjects?.first,
              let record = RecordWorkspace.loaded else { return }
        let composite = record.composite
        let sourceURLs = compositeSourceURLs(from: [saved])
        if !sourceURLs.isEmpty {
            prefetchLibraryFiles(sourceURLs) { [weak composite] in
                composite?.replan(notifyPersistence: false)
            }
        }
        // Only restore when the active project is still empty.
        if composite.project.sources.isEmpty && composite.project.scenes.count <= 1 {
            composite.loadSavedProject(saved)
        }
    }

    /// Persists the active `CompositeProject` into `libraryGlobal.compositeProjects`.
    func persistCompositeProject(_ project: CompositeProject) {
        var list = libraryGlobal.compositeProjects ?? []
        if let idx = list.firstIndex(where: { $0.id == project.id }) {
            list[idx] = project
        } else {
            list.insert(project, at: 0)
        }
        // Keep the 12 most recently touched Composite projects in the library.
        if list.count > 12 {
            list = Array(list.prefix(12))
        }
        let normalized: [CompositeProject]? = list.isEmpty ? nil : list
        let sourceURLs = compositeSourceURLs(from: [project])
        if !sourceURLs.isEmpty {
            prefetchLibraryFiles(sourceURLs) {
                RecordWorkspace.loaded?.composite.replan(notifyPersistence: false)
            }
        }
        guard libraryGlobal.compositeProjects != normalized else { return }
        libraryGlobal.compositeProjects = normalized
        pendingLibraryMutations.compositeProjects = .some(normalized)
        scheduleLibraryWrite()
    }

    /// Builds `CompositeSourceEditOverrides` for each source that has saved per-file Lutty edits
    /// (grade, crop, geometry, timeline edits, or audio edits) in this workspace.
    func compositeSourceEdits(
        for sources: [CompositeSource],
        composite: CompositeWorkspace? = nil
    ) -> [String: CompositeSourceEditOverrides] {
        guard let activeComposite = composite ?? RecordWorkspace.loaded?.composite else { return [:] }
        var overrides: [String: CompositeSourceEditOverrides] = [:]
        let baseDir = activeComposite.baseDirectory
        var unloadedSources: [URL] = []
        for source in sources {
            let url = source.resolvedURL(relativeTo: baseDir).standardizedFileURL
            let key = LibraryPathKey.normalizedFilePath(url.path)
            if saveEnabled, !loadedLibraryFiles.contains(key) {
                unloadedSources.append(url)
            }
            let matchingDecisionURL: URL? = decisions[url] != nil
                ? url
                : decisions.keys.first(where: { $0.standardizedFileURL == url })
            let matchesSelection = (url == selection?.standardizedFileURL)
            let hasSavedEdit = matchesSelection
                || matchingDecisionURL != nil
                || librarySlice.edits[key] != nil
            guard hasSavedEdit else { continue }
            let lookupURL = matchesSelection ? (selection ?? url) : (matchingDecisionURL ?? url)
            let resolved = resolvedGrade(for: lookupURL)
            let duration = activeComposite.sourceDurations[source.id]
                ?? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
            let sourceOverrides = CompositeSourceEditOverrides.from(
                grade: resolved,
                sourceDuration: duration
            )
            if !sourceOverrides.isEmpty {
                overrides[source.id] = sourceOverrides
            }
        }
        if !unloadedSources.isEmpty {
            prefetchLibraryFiles(unloadedSources) { [weak activeComposite] in
                activeComposite?.replan(notifyPersistence: false)
            }
        }
        return overrides
    }

    /// True when the Record › Composite subtab is active.
    var isCompositeActive: Bool {
        page == .record && (loadedRecord?.section ?? .capture) == .composite
    }

    /// Switches to Record › Composite and opens `url` in Single-Recording Composite region detection (Plan 81).
    func openInComposite(_ url: URL) {
        page = .record
        record.section = .composite
        record.composite.newFromSingleRecording(url: url)
    }

    /// Dispatches Plan 80 Composite shortcut actions (`1`–`9`, `n`, `b`).
    func performCompositeShortcut(_ action: ShortcutAction) {
        guard !record.composite.isEditingRegions else { return }
        switch action {
        case .compositeLayout1: record.composite.switchLayout(number: 1)
        case .compositeLayout2: record.composite.switchLayout(number: 2)
        case .compositeLayout3: record.composite.switchLayout(number: 3)
        case .compositeLayout4: record.composite.switchLayout(number: 4)
        case .compositeLayout5: record.composite.switchLayout(number: 5)
        case .compositeLayout6: record.composite.switchLayout(number: 6)
        case .compositeLayout7: record.composite.switchLayout(number: 7)
        case .compositeLayout8: record.composite.switchLayout(number: 8)
        case .compositeLayout9: record.composite.switchLayout(number: 9)
        case .compositeNextFocus: record.composite.cycleFocus()
        case .compositeCutScene: record.composite.cutSceneAtPlayhead()
        default: break
        }
    }
}

/// Routes Edit menu Undo/Redo to Record › Composite and Record › Capture Layout Studio when active,
/// delegating Unify and per-clip edits to `HistoryMenuCommands` (keeping `UnifyAutomation.swift` untouched).
struct CompositeAwareHistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.historyDocument == .composite {
            CompositeHistoryMenuItems(composite: workspace.record.composite)
        } else if workspace.historyDocument == .recordCapture {
            RecordCaptureHistoryMenuItems(record: workspace.record)
        } else {
            HistoryMenuCommands(workspace: workspace)
        }
    }
}

private struct CompositeHistoryMenuItems: View {
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        Button(composite.undoTitle ?? "Undo Composite Change", action: composite.undo)
            .disabled(!composite.canUndo)
        Button(composite.redoTitle ?? "Redo Composite Change", action: composite.redo)
            .disabled(!composite.canRedo)
    }
}

private struct RecordCaptureHistoryMenuItems: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        Button(record.undoLayoutTitle ?? "Undo Layout Change", action: record.undoLayout)
            .disabled(!record.canUndoLayout)
        Button(record.redoLayoutTitle ?? "Redo Layout Change", action: record.redoLayout)
            .disabled(!record.canRedoLayout)
    }
}
