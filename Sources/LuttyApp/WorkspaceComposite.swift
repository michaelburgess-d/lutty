import Combine
import Foundation
import LuttyCore
import SwiftUI
import LuttyComposite
import LuttyProject
import LuttyWorkflow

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
        composite.timelineControls = CompositeTimelineControls(
            state: compositeNLETimelineState,
            toggleSnapping: { [weak self] in self?.toggleTimelineSnapping() }
        )
        composite.onProjectChanged = { [weak self] project in
            self?.persistCompositeProject(project)
        }
        composite.onSourceFactsRead = { [weak self] project in
            guard let self else { return }
            if self.hasActiveProject {
                self.scheduleProjectSidecarSave(marksChange: false)
            } else {
                self.persistCompositeProject(project)
            }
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
        recordWorkspace.onStatusNotice = { [weak self] notice in
            guard let self else { return }
            self.status = notice
            self.lastCommandNotice = notice
        }
        recordWorkspace.onFailure = { [weak self] in self?.report($0) }
        recordWorkspace.onSuccess = { [weak self] in self?.succeeded(doing: $0) }
        composite.onFailure = { [weak self] in self?.report($0, isRecorded: $1) }
        composite.onSuccess = { [weak self] in self?.succeeded(doing: $0) }
        composite.onFailureShown = { [weak self] in self?.notices.resolve($0) }
        composite.showsExportResult = { [weak self] in
            guard let self else { return false }
            return self.columnRegions.showsInspector && (self.isCompositeActive || self.isCompositeExportActive)
        }
        var previousRecordSection = recordWorkspace.section
        recordSectionObserver = Publishers.CombineLatest3(
            recordWorkspace.$section,
            recordWorkspace.$phase,
            recordWorkspace.$sessionTakeMediaURLs
        )
        .removeDuplicates { lhs, rhs in lhs.0 == rhs.0 && lhs.1 == rhs.1 && lhs.2 == rhs.2 }
        .dropFirst()
        .sink { [weak self] section, _, _ in
            let enteredComposite = section == .composite && previousRecordSection != .composite
            previousRecordSection = section
            if enteredComposite {
                if self?.composeSection != .composite {
                    self?.composeSection = .composite
                }
                if self?.page != .unify {
                    self?.page = .unify
                }
                self?.finishReturningToCompositeIfNeeded()
            }
            self?.objectWillChange.send()
        }
        compositeReturnContextObserver = composite.$activeEditorReturnContext
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] context in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if context == nil, self.compositeReturn.isActive {
                        self.dismissCompositeReturnBanner()
                    }
                    self.objectWillChange.send()
                }
            }
        recordLiveTrayObserver = Publishers.Merge3(
            recordWorkspace.$plan
                .map { $0?.nextTakeNumber }
                .removeDuplicates()
                .dropFirst()
                .map { _ in () },
            recordWorkspace.stream.$isOnAir
                .removeDuplicates()
                .dropFirst()
                .map { _ in () },
            composite.$project
                .map(\.name)
                .removeDuplicates()
                .dropFirst()
                .map { _ in () }
        )
        .sink { [weak self] _ in
            MainActor.assumeIsolated {
                self?.objectWillChange.send()
            }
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
                guard let self, (self.page == .record || self.isCompositeActive), self.columnRegions.selectorCollapsed else { return }
                self.objectWillChange.send()
            }
        if !hasActiveProject, let saved = libraryGlobal.compositeProjects?.first {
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
            let failure = FailureText(doing: "apply the workflow to Composite", unaffected: "The project is unchanged.",
                                      error: error)
            automation.note(failure.text)
            report(failure)
            return
        }
        succeeded(doing: "apply the workflow to Composite")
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

    /// Loads persisted Composite projects from `libraryGlobal` once `loadLibrary()` finishes. Never runs
    /// with a project mounted: that project's `composite.json` is the live Composite state (Plan 101.2).
    func restoreCompositeProjectsFromLibrary() {
        guard !hasActiveProject,
              let saved = libraryGlobal.compositeProjects?.first,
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

    /// Persists the active `CompositeProject`: into the active project's `composite.json` sidecar while a
    /// project is mounted, otherwise into the legacy `libraryGlobal.compositeProjects` list (Project Hub).
    func persistCompositeProject(_ project: CompositeProject) {
        if hasActiveProject {
            let sourceURLs = compositeSourceURLs(from: [project])
            if !sourceURLs.isEmpty {
                prefetchLibraryFiles(sourceURLs) {
                    RecordWorkspace.loaded?.composite.replan(notifyPersistence: false)
                }
            }
            scheduleProjectSidecarSave()
            return
        }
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

    /// True when the Compose › Composite subtab is active.
    var isCompositeActive: Bool {
        page == .unify && composeSection == .composite
    }

    /// Switches to Compose › Composite and opens `url` in Single-Recording Composite region detection (Plan 81),
    /// or spawns an unsaved Talk & Composite scratch project carrying over `url`'s edits when the active project
    /// does not include Composite (`Plan 109`).
    func openInComposite(_ url: URL) {
        guard activeTabPolicy.isVisible(.composite) else {
            Task { await spawnScratchProjectFromSelection(kind: .composite, urls: [url]) }
            return
        }
        openCompositeTab()
        record.composite.newFromSingleRecording(url: url)
    }

    /// Ensures `composite.activeEditorReturnContext` is populated whenever a Composite source is opened in an
    /// editor tab via `WorkspaceRecordTray.openSourceInEditorFromComposite` (`UX-247`).
    func syncCompositeEditorReturnContext(for url: URL) {
        guard let composite = loadedRecord?.composite else { return }
        let standardized = url.standardizedFileURL
        if composite.activeEditorReturnContext?.sourceURL.standardizedFileURL == standardized {
            return
        }
        let matched = composite.sources(matching: standardized).first
        let roleTitle: String = if let matched {
            matched.region != nil ? "Region" : CompositeWorkspace.roleTitle(matched.role)
        } else {
            "Media"
        }
        composite.activeEditorReturnContext = CompositeEditorReturnContext(
            sourceURL: standardized,
            sourceRoleTitle: roleTitle,
            projectName: composite.project.name
        )
    }

    /// Returns from Styles/Picture/Audio to `Compose › Composite`, refreshing `CompositePlaybackEngine`, clearing
    /// `activeEditorReturnContext`, and posting `"<Role> source updated"` (`UX-247`).
    func completeReturnToCompositeFromEditor() {
        let roleTitle = loadedRecord?.composite.activeEditorReturnContext?.sourceRoleTitle
        let wasAlreadyComposite = isCompositeActive
        returnToCompositeFromEditor()
        if wasAlreadyComposite {
            finishReturningToCompositeIfNeeded(roleTitle: roleTitle)
        } else if let roleTitle, !roleTitle.isEmpty {
            let notice = "\(roleTitle) source updated"
            loadedRecord?.composite.clearEditorReturnContext()
            if lastCommandNotice != notice {
                status = notice
                lastCommandNotice = notice
            }
        }
    }

    /// Finalises returning to `Record › Composite`: refreshes `CompositePlaybackEngine`, clears any active
    /// editor return context, and posts `"<Role> source updated"` when returning from `Fix in Editor…` (`UX-247`).
    func finishReturningToCompositeIfNeeded(roleTitle: String? = nil) {
        let resolvedRole = roleTitle ?? loadedRecord?.composite.activeEditorReturnContext?.sourceRoleTitle
        loadedRecord?.composite.clearEditorReturnContext()
        dismissCompositeReturnBanner()
        loadedRecord?.composite.refreshSourceEditsAndInvalidateIfNeeded()
        if let resolvedRole, !resolvedRole.isEmpty {
            let notice = "\(resolvedRole) source updated"
            status = notice
            lastCommandNotice = notice
        }
    }

    /// Dismisses the `Back to Composite` UXP-4 mode bar pill and tray breadcrumb without switching tabs (`UX-247`).
    func dismissCompositeEditorReturnContext() {
        loadedRecord?.composite.clearEditorReturnContext()
        dismissCompositeReturnBanner()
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

/// Retired (plan 65 UX-009, verified for plan 57 UX-023): this view's own Composite / Capture Undo pair merged
/// into the Edit menu's single dynamic pair in `LuttyApp.swift` (`UnifiedHistoryMenuCommands`, replacing the
/// system `.undoRedo` group), which routes all stacks (`edits`, `reel`, `composite`, `recordCapture`,
/// `workflowGraph`) through `Workspace.performHistory(_:)` and preserves native text-field Undo (`"Undo Typing"`)
/// while a text field has focus. Only a forwarding shim remains so `WorkflowAwareHistoryMenuCommands`
/// (`WorkspaceWorkflowGraph.swift`) keeps compiling without duplicating Undo/Redo items.
struct CompositeAwareHistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        UnifiedHistoryMenuCommands(workspace: workspace)
    }
}
