import LuttyCore
import SwiftUI

/// What Batch's Apply section commits to the selection. Each choice uses an existing committing path, so every apply
/// is one undo step, is recorded by Automation and has a CLI command.
enum BatchApplyKind: String, CaseIterable {
    /// Enhance Batch (`enhanceBatch`). CLI: `edit enhance --scope selection`.
    case enhance = "Enhance"
    /// Paste or Paste Special from `EditClipboard`. CLI: `edit copy-from PATH --scope selection [--groups]`.
    case copiedEdits = "Copied Edits"
    /// A saved recipe through `applySavedRecipe`. CLI: `edit recipe --recipe-file PATH --scope selection [--groups]`.
    case recipe = "Recipe"
    /// A saved workflow through `runAutomation`. CLI: `automation preview|apply WORKFLOW --saved --scope selection`.
    case workflow = "Workflow"
}

/// Batch's inspector: the selection, edits applied to it, and its export. Apply commits edits with one undo, so the
/// preview and grid show what Export renders; Export adds nothing at export time.
struct BatchPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var clipboard = EditClipboard.shared
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var versions: MediaVersionsController
    @StateObject private var audioMatch = BatchAudioMatchController()

    init(workspace: Workspace) {
        self.workspace = workspace
        self.automation = workspace.automation
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _versions = ObservedObject(wrappedValue: workspace.versions)
    }

    var body: some View {
        LuttyDisclosure("Selection", id: "batch.selection", detail: EditSummaryGenerator.configurationSummary(
            for: .selection(selected: workspace.batchSelection.count, total: workspace.media.count)
        )) { selectionSection }
            .resetAction(title: "Reset Selection & Sorting",
                         detail: "Clear the selection and restore default sorting and grouping.",
                         disabled: !workspace.canResetBatchSelectionSection) {
                workspace.resetBatchSelectionSection()
            }
        // A tutorial step on a control inside a section holds that section open.
        LuttyDisclosure("Apply", id: "batch.apply", detail: EditSummaryGenerator.configurationSummary(
            for: .batchScope(scopeLabel: count == 0 ? "No selection" : FileScopeLabel.selectedFiles(count))
        ), revealed: expects { step in
            if case .applyKind = step { return true }
            return step == .apply
        }) { applySection }
            .paletteTarget(.batchApply)
        LuttyDisclosure("Audio", id: "batch.audio") { audioSection }
            .sheet(isPresented: $audioMatch.isPresented) {
                BatchAudioMatchSheet(workspace: workspace, controller: audioMatch)
            }
        LuttyDisclosure("Match", id: "batch.match") { MatchBatchControls(workspace: workspace) }
        LuttyDisclosure("Export", id: "batch.export", revealed: expects { step in
            if case .batchPreset = step { return true }
            return step == .batchExport
        }) { exportSection }
            .paletteTarget(.batchExport)
    }

    private func expects(_ matches: (TutorialTarget) -> Bool) -> Bool {
        tutorials.expected.map(matches) ?? false
    }

    private var count: Int { workspace.batchSelection.count }

    /// The selection in library order, hidden files included.
    private var targets: [URL] {
        LibrarySelection.ordered(workspace.batchSelection, shown: workspace.visibleMedia, library: workspace.media)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Selection

    @ViewBuilder private var selectionSection: some View {
        let shown = workspace.visibleMedia.count
        let hidden = workspace.hiddenSelectionCount
        Text("\(count) selected · \(shown) shown")
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityIdentifier("lutty.batch.selectionCount")
        if workspace.media.isEmpty {
            note("No files are open. Open a folder or import from Photos, then select the files to work on.")
        } else if hidden > 0 {
            note("\(hidden) selected \(hidden == 1 ? "file is" : "files are") hidden by filters. "
                 + "Apply and Export include \(hidden == 1 ? "it" : "them").")
        }
        if count == 0 && workspace.columnRegions.selectorCollapsed {
            LuttyIconButton(
                title: "Show Media",
                systemImage: "photo.on.rectangle",
                detail: "Open the shared media tray to select files for Batch.",
                showsTitle: true
            ) {
                workspace.showLayoutRegion(.selector)
            }
            .accessibilityIdentifier("lutty.batch.showMedia")
        }
        HStack(spacing: 8) {
            // Not the Apply button's check-in-a-circle: this one changes the selection, that one commits edits.
            LuttyIconButton(title: "Select All", systemImage: "checklist.checked",
                            detail: "Select every file in the library, including files hidden by filters.") {
                workspace.batchSelection = Set(workspace.media)
            }
            .disabled(workspace.media.isEmpty || count == workspace.media.count)
            LuttyIconButton(title: "Select Shown", systemImage: "checklist", detail: "Add every file shown to the selection.",
                            shortcut: .selectVisible, action: workspace.selectShown)
                .disabled(workspace.visibleMedia.isEmpty)
            LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                            detail: "Deselect every file, including files hidden by filters.",
                            shortcut: .clearSelection, action: workspace.clearSelection)
                .disabled(count == 0)
        }
        currentAsset
        LuttyPicker("Sort", selection: $workspace.mediaSort,
                    choices: MediaSort.allCases.map { .init($0, $0.rawValue) })
        LuttyPicker("Group", selection: $workspace.mediaGroup,
                    choices: MediaGroup.allCases.map { .init($0, $0.rawValue) })
        MediaVersionsBar(workspace: workspace, versions: versions)
        PhotosImportControl(workspace: workspace, selectsImported: true) {
            LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, action: workspace.openFolder)
            // Triage first: Media in Cull mode scores, stacks and marks the shoot; Select Picks for Batch comes back.
            LuttyIconButton(title: "Cull Folder…", systemImage: "checkmark.rectangle.stack",
                            detail: "Open Media in Cull mode to score shots, group bursts and mark picks with P and X. "
                                + "Select Picks for Batch brings them back here.",
                            action: workspace.cullFolder)
                .accessibilityIdentifier("lutty.batch.cullFolder")
        }
        // The section's hand-offs to Unify and Record › Composite.
        LuttyIconButton(title: "Make Reel from Selection", systemImage: Page.unify.icon,
                        detail: count == 0 ? "Select files first."
                            : "Add the \(count) selected \(count == 1 ? "file" : "files") to the end of the Unify reel in "
                                + "library order, then open Unify. Files already in the reel keep their place.",
                        showsTitle: true, action: workspace.makeReelFromSelection)
            .disabled(count == 0)
            .accessibilityIdentifier("lutty.batch.makeReel")
        LuttyIconButton(title: "Compose Selected in Record › Composite…", systemImage: "rectangle.3.group",
                        detail: count < 2 ? "Select 2 or more files to compose together in Record › Composite."
                            : "Add the \(count) selected files to Record › Composite with smart roles and fit the best starter layout.",
                        showsTitle: true, action: workspace.composeSelectedInComposite)
            .disabled(count < 2)
            .accessibilityIdentifier("lutty.batch.composeInRecord")
    }

    /// The file in the preview and whether it is selected, with the same toggle as its check in the grid.
    @ViewBuilder
    private var currentAsset: some View {
        if let current = workspace.selection {
            let member = workspace.batchSelection.contains(current)
            HStack(spacing: 8) {
                Image(systemName: "eye.fill").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.mediaTitle(current)).lineLimit(1).truncationMode(.middle)
                    Text(member ? "Current, selected" : "Current, not selected")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LuttyIconButton(title: member ? "Remove Current" : "Add Current",
                                systemImage: member ? "minus.circle" : "plus.circle",
                                detail: member ? "Remove the file in the preview from the selection."
                                    : "Add the file in the preview to the selection.") {
                    workspace.toggleSelection(current, extends: false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.batch.current")
        }
    }

    // MARK: Apply

    @ViewBuilder private var applySection: some View {
        // Every click reports its kind to the tutorial, so choosing the kind already shown still counts.
        LuttySegments(title: "What", selection: Binding(get: { workspace.batchApplyKind }, set: { kind in
                          workspace.batchApplyKind = kind
                          tutorials.perform(.applyKind(kind))
                      }),
                      choices: BatchApplyKind.allCases.map { .init($0, $0.rawValue) }, symbol: symbol)
            .disabled(workspace.batchEnhance.running || automation.running)
            .tutorialTarget(expectedTarget { if case .applyKind = $0 { true } else { false } })
        // The segments are icons, so the choice is named below them. VoiceOver reads it from the selected segment.
        Text(workspace.batchApplyKind.rawValue)
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityHidden(true)
        switch workspace.batchApplyKind {
        case .enhance: enhanceControls
        case .copiedEdits: copiedEditsControls
        case .recipe:
            RecipeControls(workspace: workspace, batch: true)
            if let recipe = workspace.workflow.batchRecipe {
                if recipe.hasPointFocusDepth && workspace.workflow.batchRecipeGroups.contains(.picture) {
                    note("Depth focus point is specific to source framing; enable Auto-focus foreground to focus each target automatically.")
                    Toggle("Auto-focus foreground per file", isOn: Binding(
                        get: { workspace.workflow.batchAutoFocusDepth },
                        set: { workspace.workflow.batchAutoFocusDepth = $0 }
                    ))
                    .font(LuttyTheme.secondaryFont)
                }
                if recipe.hasClickSmartMasks && workspace.workflow.batchRecipeGroups.contains(.styles) {
                    note("Click mask is specific to source framing; review prompts on target media.")
                }
            }
        case .workflow: workflowControls
        }
        if !(workspace.batchApplyKind == .enhance && workspace.batchEnhance.running) {
            let availability = applyAvailability
            // Point-of-action count (`UX-007`): the title names its targets, not just their number.
            LuttyIconButton(title: count == 0 ? "Apply"
                                : FileScopeLabel.actionTargetLabel(verb: "Apply to", count: count),
                            systemImage: "checkmark.circle",
                            detail: availability.disabledReason ?? applyDetail,
                            prominent: true, showsTitle: true, action: apply)
                .disabled(availability.isDisabled)
                .accessibilityIdentifier("lutty.batch.apply")
                .tutorialTarget(.apply)
            if let reason = availability.disabledReason { note(reason) }
        }
        if workspace.batchApplyKind == .workflow { AutomationRunReport(automation: automation) }
    }

    /// The step the tutorial expects when `matches` accepts it, so a control whose step carries a value (a kind or
    /// a preset) is marked with that exact step.
    private func expectedTarget(_ matches: (TutorialTarget) -> Bool) -> TutorialTarget? {
        tutorials.expected.flatMap { matches($0) ? $0 : nil }
    }

    private func symbol(_ kind: BatchApplyKind) -> String {
        switch kind {
        case .enhance: "wand.and.rays"
        case .copiedEdits: "doc.on.clipboard"
        case .recipe: "list.bullet.rectangle"
        case .workflow: Page.automation.icon
        }
    }

    private var applyDetail: String {
        let what = switch workspace.batchApplyKind {
        case .enhance: "Run the corrections chosen in Settings › Editing › Enhance on"
        case .copiedEdits: "Paste the copied Styles, Picture and Auto edits onto"
        case .recipe: "Apply the recipe's ticked groups to"
        case .workflow: "Apply the workflow's steps to"
        }
        return what + " every selected file, including files hidden by filters. One Undo restores them all."
    }

    /// Why Apply cannot run now, as one `ActionAvailability` predicate (`UX-010`): the button's
    /// enabled state, its tooltip and the inline note below it all read this value.
    private var applyAvailability: ActionAvailability {
        .firstBlocker([
            .when(count > 0, disabledReason: "Select files first."),
            .from(disabledReason: applyKindUnavailableReason),
        ])
    }

    private var applyUnavailableReason: String? { applyAvailability.disabledReason }

    /// Why the chosen Apply kind cannot run on a non-empty selection, or nil.
    private var applyKindUnavailableReason: String? {
        switch workspace.batchApplyKind {
        case .enhance:
            return workspace.batchEnhanceUnavailableReason
        case .copiedEdits:
            if clipboard.applying { return "Wait for the paste to finish." }
            return workspace.canPasteEdits ? nil : "Copy a file’s edits first."
        case .recipe:
            guard workspace.workflow.batchRecipe != nil else { return "Choose a recipe, or save one from the current file." }
            return workspace.workflow.batchRecipeGroups.isEmpty ? "Tick at least one group." : nil
        case .workflow:
            guard automation.batchWorkflow != nil else { return "Choose a saved workflow." }
            if automation.running { return "Wait for the running workflow to finish." }
            return automation.canEdit ? nil : "Pause recording, or wait for the workflow library to load."
        }
    }

    private func apply() {
        let files = targets
        guard !files.isEmpty, applyUnavailableReason == nil else { return }
        switch workspace.batchApplyKind {
        case .enhance:
            workspace.enhanceBatch()
        case .copiedEdits:
            workspace.pasteEdits(to: Set(files))
        case .recipe:
            guard let recipe = workspace.workflow.batchRecipe else { return }
            let groups = workspace.workflow.batchRecipeGroups
            let autoFocusDepth = workspace.workflow.batchAutoFocusDepth
            Task { await workspace.applySavedRecipe(recipe, groups: groups, targets: Set(files),
                                                    autoFocusDepthForeground: autoFocusDepth) }
        case .workflow:
            guard let workflow = automation.batchWorkflow else { return }
            workspace.runAutomation(workflow, on: files, purpose: .apply)
        }
    }

    /// Enhance for every selected file, hidden ones included, with the steps chosen in Settings › Editing › Enhance.
    @ViewBuilder
    private var enhanceControls: some View {
        let state = workspace.batchEnhance
        note("Runs the corrections chosen in Settings › Editing › Enhance on each selected file. Each file is "
             + "analysed itself.")
        if state.running {
            // Apply to N is hidden while Enhance runs, so its tutorial step highlights the progress instead.
            HStack(spacing: 8) {
                if state.showsProgress {
                    ProgressView(value: Double(state.done), total: Double(max(state.total, 1)))
                        .frame(maxWidth: 120)
                        .accessibilityLabel("Enhancing the selection")
                        .accessibilityValue("\(state.done) of \(state.total)")
                    Text("Enhancing \(min(state.done + 1, state.total)) of \(state.total)…")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                LuttyIconButton(title: "Cancel Enhance", systemImage: "xmark.circle",
                                detail: "Stop Enhance. Nothing is changed until every file has been analysed.",
                                showsTitle: true, action: workspace.cancelBatchEnhance)
                Spacer(minLength: 0)
            }
            .tutorialTarget(.apply)
        }
        if let summary = state.summary, !state.running {
            note(summary).accessibilityIdentifier("lutty.batch.enhanceSummary")
        }
    }

    /// Copy the current file's edits, then paste them onto the selection. Paste Special chooses the groups.
    @ViewBuilder
    private var copiedEditsControls: some View {
        let _ = clipboard.pasteboardChangeCount
        note(workspace.canPasteEdits || clipboard.applying
             ? "Edits are copied. Apply pastes Styles, Picture and Auto; Paste Special chooses the groups. "
                + "The file they were copied from is skipped."
             : "Copy the edits of the current file, then apply them to the selection.")
        HStack(spacing: 8) {
            LuttyIconButton(title: "Copy from Current", systemImage: "doc.on.doc",
                            detail: workspace.selection == nil ? "Show a file in the preview to copy its edits."
                                : "Copy the edits of the file in the preview.", showsTitle: true) {
                workspace.copyEdits()
            }
            .disabled(workspace.selection == nil)
            LuttyIconButton(title: "Paste Special…", systemImage: "list.bullet.clipboard",
                            detail: "Choose which groups of the copied edits to paste onto the selection. "
                                + "One Undo restores every file.",
                            showsTitle: true) {
                workspace.pasteEditsSpecial(to: Set(targets))
            }
            .disabled(count == 0 || !workspace.canPasteEdits)
        }
    }

    /// The saved workflow to apply, with a dry-run Preview and optional Graph pipeline view.
    /// Workflows' Use in Batch chooses one here.
    @ViewBuilder
    private var workflowControls: some View {
        let workflows = automation.saved.filter(\.runsOnFiles)
        LuttyPicker("Workflow", selection: $automation.batchWorkflowID,
                    choices: [.init(nil, "None")] + workflows.map { .init($0.id, $0.name) })
            .disabled(automation.running)
        if automation.loaded, workflows.isEmpty {
            note("Record and save a workflow on the Workflows page to apply it to the selection.")
        }
        if let workflow = automation.batchWorkflow {
            LuttySegments(
                title: "Batch Pipeline View",
                selection: $automation.batchViewMode,
                choices: WorkflowViewMode.allCases.map { .init($0, $0.title) },
                showsTitle: true,
                symbol: { $0.symbol }
            )
            if workflow.hasBranchingGraph {
                let nodeCount = workflow.effectiveGraph.nodes.count(where: { !$0.isInput })
                Text("Branched · \(nodeCount) \(nodeCount == 1 ? "node" : "nodes")")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(LuttyTheme.accent.opacity(0.14)))
            }
            ForEach(workflow.smartMaskWarnings(), id: \.self) { warning in
                note(warning)
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "Preview", systemImage: "eye",
                                detail: "Check which selected files the workflow can run on. Nothing is changed.",
                                showsTitle: true) {
                    workspace.runAutomation(workflow, on: targets, purpose: .preview)
                }
                .disabled(count == 0 || automation.running || !automation.canEdit)
                LuttyIconButton(title: automation.dryRunRunning ? "Flow…" : "Preview Flow",
                                systemImage: "play.circle",
                                detail: "Inspect live branch counts across the active media selection.",
                                showsTitle: true) {
                    workspace.runWorkflowDryRun()
                }
                .disabled(workspace.workflowDryRunTargets.isEmpty || automation.dryRunRunning)
            }
            if automation.batchViewMode == .graph {
                LuttyIconButton(title: "Edit in Workflows", systemImage: "pencil",
                                detail: "Open this workflow in Workflows › Graph to edit nodes and branches.",
                                showsTitle: true) {
                    workspace.openBatchWorkflowInGraphEditor(selectingNodeID: automation.selectedBatchNodeID)
                }
                if let nodeID = automation.selectedBatchNodeID,
                   let node = workflow.effectiveGraph.node(id: nodeID) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(node.displayTitle)
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                            Spacer(minLength: 4)
                            Text(node.preflightStatus.displayTitle)
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        Text(node.parameterSummary(availableStyleTitles: workspace.workflowStyleTitles))
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                }
            }
            if let report = automation.dryRunReport, automation.dryRunWorkflowID == workflow.id {
                let graph = workflow.effectiveGraph
                let branchPills: [(id: String, label: String, count: Int, paths: [String])] = graph.nodes.flatMap { node -> [(String, String, Int, [String])] in
                    guard let countsByPort = report.portCounts[node.id], !countsByPort.isEmpty else { return [] }
                    switch node.kind {
                    case .ifElse:
                        return [WorkflowPort.trueBranch, .falseBranch].compactMap { port in
                            let c = countsByPort[port.rawToken] ?? 0
                            guard c > 0 else { return nil }
                            let name = port == .trueBranch ? "True" : "False"
                            let paths = report.portItems[node.id]?[port.rawToken] ?? []
                            return ("\(node.id.uuidString):\(port.rawToken)", "\(node.displayTitle) · \(name) (\(c))", c, paths)
                        }
                    case .switchRoute(let cases):
                        let ports = (0..<cases.count).map { WorkflowPort.route($0) } + [.elseBranch]
                        return ports.compactMap { port in
                            let c = countsByPort[port.rawToken] ?? 0
                            guard c > 0 else { return nil }
                            let name: String
                            if case .route(let idx) = port, cases.indices.contains(idx) {
                                name = cases[idx].label
                            } else {
                                name = "Else"
                            }
                            let paths = report.portItems[node.id]?[port.rawToken] ?? []
                            return ("\(node.id.uuidString):\(port.rawToken)", "\(node.displayTitle) · \(name) (\(c))", c, paths)
                        }
                    default:
                        return []
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Flow: \(report.completedItems) matched"
                         + (report.filteredOutItems > 0 ? ", \(report.filteredOutItems) filtered out" : "")
                         + (report.failedItems > 0 ? ", \(report.failedItems) failed" : ""))
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                    if !branchPills.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 5)], alignment: .leading, spacing: 5) {
                            ForEach(branchPills, id: \.id) { pill in
                                Button {
                                    workspace.selectRoutedWorkflowFiles(pill.paths, label: pill.label)
                                } label: {
                                    Text(pill.label)
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                        .foregroundStyle(LuttyTheme.accent)
                                        .lineLimit(1)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        } else {
            LuttyIconButton(title: "Preview", systemImage: "eye",
                            detail: "Check which selected files the workflow can run on. Nothing is changed.",
                            showsTitle: true) {}
                .disabled(true)
        }
    }

    // MARK: Audio

    /// Match Audio for the selected videos: one sheet measures them, previews the changes and applies them as one
    /// undoable step.
    @ViewBuilder private var audioSection: some View {
        let selected = targets
        let videos = selected.filter(GradeEngine.isVideo).count
        let stills = selected.count - videos
        Text(videos == 0 ? "No videos selected" : "\(videos) selected \(videos == 1 ? "video" : "videos")")
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityIdentifier("lutty.batch.audioCount")
        note("Match Audio sets each selected video’s gain, rumble filter, denoise and EQ so they sound alike, "
             + "with one Undo." + (stills > 0 ? " \(stills) selected \(stills == 1 ? "photo is" : "photos are") skipped." : ""))
        // One predicate for the button, its tooltip and the note below (`UX-010`).
        let availability = ActionAvailability.firstBlocker([
            .when(videos > 0, disabledReason: "Select one or more videos first."),
            .when(!workspace.batchEnhance.running, disabledReason: "Wait for Enhance to finish."),
            .when(!automation.running, disabledReason: "Wait for the running workflow to finish."),
        ])
        let reason = availability.disabledReason
        LuttyIconButton(title: "Match Audio…", systemImage: "waveform",
                        detail: reason ?? "Measure the \(videos) selected \(videos == 1 ? "video" : "videos") and "
                            + "preview matched levels and tone.",
                        showsTitle: true) {
            audioMatch.open(workspace: workspace)
        }
        .disabled(availability.isDisabled)
        .accessibilityIdentifier("lutty.batch.matchAudio")
        if let reason, videos > 0 { note(reason) }
        // Shown only while the matched selection is still selected, so its Undo claim stays true to what is shown.
        if let summary = audioMatch.lastSummary, audioMatch.lastSummarySelection == workspace.batchSelection {
            note("Last match: " + summary).accessibilityIdentifier("lutty.batch.matchAudioSummary")
        }
    }

    // MARK: Export

    @ViewBuilder private var exportSection: some View {
        let guidedBatchExport = expects { step in
            if case .batchPreset = step { return true }
            return step == .batchExport
        }
        if !guidedBatchExport {
            LuttyPicker("Mode", selection: $workspace.batchExportMode,
                        choices: [.init(.files, "Files"), .init(.exportSet, "Export Set"), .init(.carousel, "Carousel")])
        }
        if !guidedBatchExport && workspace.batchExportMode == .carousel {
            let carouselTargets = (workspace.batchCarouselUseGridOrder && workspace.hasCustomProfileGridOrder)
                ? ProfileGridLayout.ordered(targets, customOrder: workspace.libraryGlobal.profileGridOrder?[workspace.profileGridOrderKey])
                : targets
            let previewPlan = CarouselBatchPlan.resolve(
                sources: carouselTargets,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: workspace.batchCarouselOptions
            )
            BatchCarouselExportControls(workspace: workspace, targets: carouselTargets, plan: previewPlan)
            let eligible = previewPlan.slides.count
            let exportTitle = eligible == 0 ? "Export Carousel" : "Export \(eligible) \(eligible == 1 ? "Slide" : "Slides")"
            let exportDetail: String = if count == 0 {
                "Select files to export as a carousel."
            } else if eligible == 0 {
                "None of the selected files are compatible with \(workspace.batchCarouselOptions.frame.title)."
            } else {
                "Export \(eligible) ordered carousel \(eligible == 1 ? "slide" : "slides") into one numbered subfolder."
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: exportTitle, systemImage: "square.and.arrow.up",
                                detail: exportDetail,
                                shortcut: .exportBatch, prominent: true, showsTitle: true, action: workspace.exportBatch)
                    .disabled(count == 0 || eligible == 0)
                    .accessibilityIdentifier("lutty.batch.export")
                    .tutorialTarget(.batchExport)
                if !workspace.exportJobs.isEmpty {
                    LuttyIconButton(title: "Export Queue", systemImage: "tray.full",
                                    detail: "Open the Export tab to follow the queued exports.",
                                    showsTitle: true) {
                        workspace.page = .export
                    }
                }
            }
            if count == 0 { note("Select files to export.") }
        } else if !guidedBatchExport && workspace.batchExportMode == .exportSet {
            BatchExportSetControls(workspace: workspace, targets: targets)
        } else if !guidedBatchExport {
            BatchFilesExportControls(workspace: workspace, targets: targets)
        } else {
            // Every choice reports its preset to the tutorial, so choosing the preset already shown still counts.
            LuttyPicker("Preset", selection: Binding(get: { workspace.batchTarget }, set: { target in
                            workspace.batchTarget = target
                            tutorials.perform(.batchPreset(target))
                        }),
                        choices: ExportTarget.paletteCases.map { .init($0, $0.title) })
                .tutorialTarget(expectedTarget { if case .batchPreset = $0 { true } else { false } })
            if [.custom, .customPhoto, .customVideo].contains(workspace.batchTarget) {
                let selected = workspace.batchSelection
                CustomExportControls(settings: $workspace.batchCustomExport,
                                     showsStill: selected.isEmpty || selected.contains(where: GradeEngine.isStill),
                                     showsVideo: selected.isEmpty || selected.contains(where: GradeEngine.isVideo))
            }
            if targets.isEmpty || targets.contains(where: GradeEngine.isVideo) {
                LuttyPicker(
                    "High-FPS Conform",
                    selection: $workspace.batchConformHighFPS,
                    choices: HighFPSConform.BatchOption.allCases.map { .init($0, $0.title) }
                )
            }
            let incompatible = workspace.exportMediaIncompatibleCount(for: workspace.batchTarget, in: targets)
            if count > 0, incompatible > 0 {
                Label(
                    incompatible == count
                        ? "All \(count) selected \(count == 1 ? "item is" : "items are") incompatible with \(workspace.batchTarget.title) and will be skipped."
                        : "\(incompatible) of \(count) selected \(incompatible == 1 ? "item is" : "items are") incompatible with \(workspace.batchTarget.title) and will be skipped.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
            note("Each selected file exports with the edits it has now to an export-batch folder beside its source. "
                 + "Nothing is added at export time, so apply edits first.")
            let allIncompatible = count > 0 && incompatible == count
            let exportDetail: String = if count == 0 {
                "Select files to export."
            } else if allIncompatible {
                "None of the selected files are compatible with \(workspace.batchTarget.title)."
            } else {
                "Queue every selected file for export, including files hidden by filters."
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: count == 0 ? "Export"
                                    : FileScopeLabel.actionTargetLabel(verb: "Export", count: count),
                                systemImage: "square.and.arrow.up",
                                detail: exportDetail,
                                shortcut: .exportBatch, prominent: true, showsTitle: true, action: workspace.exportBatch)
                    .disabled(count == 0 || allIncompatible)
                    .accessibilityIdentifier("lutty.batch.export")
                    .tutorialTarget(.batchExport)
                if !workspace.exportJobs.isEmpty {
                    // Not Paste Special's clipboard list, which sits just above in Copied Edits.
                    LuttyIconButton(title: "Export Queue", systemImage: "tray.full",
                                    detail: "Open the Export tab to follow the queued exports.",
                                    showsTitle: true) {
                        workspace.page = .export
                    }
                }
            }
            if count == 0 { note("Select files to export.") }
        }
    }
}
