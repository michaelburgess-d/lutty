import LuttyProject
import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyWorkflow

/// Pinned UXP-2 Run primary action header for Workflows (`UX-108`, Plan 116 §2.2).
/// Mounted inside `AutomationPanel` when `showsPinnedHeader` is true, or pinned above the scroll view in `WorkspacePane`.
struct WorkflowsPrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject private var models: ModelStoreController

    init(workspace: Workspace, automation: AutomationWorkspace) {
        self.workspace = workspace
        self.automation = automation
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private struct RunBlocker {
        let label: String
        let fix: (() -> Void)?
    }

    private var isRecording: Bool {
        automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite
    }

    private var runsOnFiles: Bool { automation.draft.runsOnFiles }

    private var busyReason: String? {
        guard automation.loaded else { return nil }
        if automation.running { return "Wait for the running workflow to finish." }
        if isRecording { return "Pause recording first." }
        if !automation.canEdit { return "Wait for the workflow to finish saving or processing steps." }
        return nil
    }

    /// Evaluates missing downloadable ML models for the active draft and run scope (`UX-215`).
    private var workflowModelPreflightReport: ModelPreflight.Report {
        guard automation.draft.actionableCount > 0 else { return .ready }
        let targetCount: Int = switch automation.runScope {
        case .current: workspace.selection == nil ? 0 : 1
        case .selected: workspace.workflowTargets(for: .selected).count
        case .picked: workspace.workflowTargets(for: .picked).count
        case .shown: workspace.workflowTargets(for: .shown).count
        case .unifyReel: workspace.workflowTargets(for: .unifyReel).count
        case .compositeProject: 0
        }
        guard targetCount > 0 else { return .ready }
        return ModelPreflight.evaluateWorkflow(
            automation.draft,
            fileCount: targetCount,
            statusForModel: { workspace.modelPreflightStatus(for: $0) },
            isOffline: models.isOffline
        )
    }

    var body: some View {
        let allowedScopes = automation.allowedRunScopes(for: workspace.activeTabPolicy)
        let scopeChoices = allowedScopes.map { scope in
            LuttyChoice(scope, workspace.workflowScopeLabel(scope))
        }
        let blocker = currentRunBlocker
        let modelReport = workflowModelPreflightReport
        let canPreview = blocker == nil && !automation.running
        let applyTitle = modelReport.partialActionTitle(verb: "Apply") ?? "Apply"
        let summaryShownInBlocker = blocker == nil && modelReport.isFullyBlocked
        let primaryBlockedReason: PrimaryActionHeader.BlockedReason? = {
            if let blocker {
                return .init(message: blocker.label, detail: blocker.label, openFixingSection: blocker.fix)
            }
            if modelReport.isFullyBlocked, let msg = modelReport.headerSummary {
                return .init(
                    message: msg,
                    detail: "Download the required on-device model in Settings › On-Device Models before applying."
                ) {
                    workspace.openInspectorSection("settings.models.available")
                }
            }
            return nil
        }()

        Group {
            if automation.running {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    scopeRow(choices: scopeChoices, disabled: true)
                    runningProgressBar
                }
            } else {
                PrimaryActionHeader(
                    title: applyTitle,
                    systemImage: "checkmark.circle",
                    consequence: runConsequenceLine,
                    blockedReason: primaryBlockedReason,
                    identifier: "lutty.workflows.primaryAction"
                ) {
                    executeCurrentScope(purpose: .apply)
                }
                .topAccessory {
                    scopeRow(choices: scopeChoices, disabled: automation.running || scopeChoices.isEmpty)
                }
                .trailingActions {
                    LuttyIconButton(
                        title: "Preview",
                        systemImage: "eye",
                        detail: blocker?.label ?? "Check what this workflow will do on \(workspace.workflowScopeLabel(automation.runScope)). Nothing is changed.",
                        prominent: false,
                        showsTitle: true
                    ) {
                        executeCurrentScope(purpose: .preview)
                    }
                    .disabled(!canPreview)
                    .accessibilityIdentifier("lutty.workflows.preview")
                }
                .banner {
                    if !modelReport.isReady {
                        ModelPreflightHeaderBanner(report: modelReport, showsSummary: !summaryShownInBlocker) {
                            workspace.downloadRequiredModels(from: modelReport)
                        }
                    }
                }
                .tutorialTarget(.runWorkflow)
            }
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.workflows.runHeader")
        .onAppear {
            automation.clampRunScope(for: workspace.activeTabPolicy)
        }
        .onChange(of: workspace.activeTabPolicy) { _, policy in
            automation.clampRunScope(for: policy)
        }
        .task {
            await models.refreshIfNeeded()
        }
    }

    private func scopeRow(choices: [LuttyChoice<WorkflowRunScope>], disabled: Bool) -> some View {
        let counts = workspace.fileScopeCounts
        return HStack(spacing: 6) {
            LuttyPicker(
                "Run Scope",
                selection: $automation.runScope,
                choices: choices,
                showsTitle: true
            )
            .disabled(disabled)
            .optionTooltip("Run Scope", detail: "The files this workflow runs on.")
            .accessibilityIdentifier("lutty.workflows.runScope")

            if automation.runScope.runsOnFiles {
                LuttyTitleMenu(
                    "Select…",
                    detail: "Adjust selected files or reveal the Media Tray.",
                    accessibilityLabel: "Adjust selection"
                ) {
                    Button("Select Shown (\(counts.shown))", action: workspace.selectShown)
                        .disabled(workspace.visibleMedia.isEmpty)
                    Button("Select Five Stars (\(counts.picked))", action: workspace.selectPicks)
                        .disabled(counts.picked == 0)
                    Button("Select All (\(counts.total))") {
                        workspace.batchSelection = Set(workspace.pictures)
                    }
                    .disabled(workspace.media.isEmpty || counts.selected == counts.total)
                    Button("Clear Selection", action: workspace.clearSelection)
                        .disabled(counts.selected == 0)
                    Divider()
                    Button("Adjust Selection in Media") {
                        workspace.page = .media
                        LuttySectionRegistry.open("media.selection")
                    }
                    if workspace.columnRegions.selectorCollapsed {
                        Button("Show Media Tray") {
                            workspace.showLayoutRegion(.selector)
                        }
                    }
                }
                .fixedSize()
                .disabled(disabled)
                .accessibilityIdentifier("lutty.workflows.adjustSelection")
            }
        }
    }

    @ViewBuilder private var runningProgressBar: some View {
        let activeJob = workspace.activeAutomationJob
        HStack(spacing: 8) {
            if let fraction = activeJob?.fraction, fraction.isFinite {
                ProgressView(value: min(max(fraction, 0), 1))
                    .frame(maxWidth: 120)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(activeJob?.progressPercentText.map { "Running… \($0)" } ?? "Running…")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
            Spacer(minLength: 0)
            if activeJob?.cancellable == true {
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark.circle",
                    detail: "Stop the running workflow. Nothing is committed until all files complete.",
                    showsTitle: true,
                    action: workspace.cancelRunningWorkflow
                )
                .accessibilityIdentifier("lutty.workflows.cancelRun")
            }
        }
    }

    private var runConsequenceLine: String {
        let trimmedName = automation.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedName.isEmpty ? "Untitled Workflow" : trimmedName
        let count = automation.draft.actionableCount
        let stepsText = "\(count) \(count == 1 ? "step" : "steps")"
        let scopeText = workspace.workflowScopeLabel(automation.runScope)
        return "Apply '\(name)' · \(stepsText) · \(scopeText) · one Undo"
    }

    private var currentRunBlocker: RunBlocker? {
        if automation.draft.actionableCount == 0 {
            return RunBlocker(label: "No steps yet — Record Steps") {
                LuttySectionRegistry.open("workflows.record")
            }
        }
        if isRecording {
            return RunBlocker(label: "Pause recording first — Record Steps") {
                workspace.pauseWorkflowRecording()
            }
        }
        if let busy = busyReason {
            return RunBlocker(label: busy, fix: nil)
        }
        switch automation.runScope {
        case .current:
            if !runsOnFiles {
                return fileScopeOnlySetStepsBlocker
            }
            if workspace.selection == nil {
                return RunBlocker(label: "Open a file first — Media") {
                    workspace.page = .media
                    LuttySectionRegistry.open("media.library")
                }
            }
        case .selected:
            if !runsOnFiles {
                return fileScopeOnlySetStepsBlocker
            }
            if workspace.batchSelection.isEmpty {
                return RunBlocker(label: "Select files first — Media › Selection") {
                    workspace.page = .media
                    LuttySectionRegistry.open("media.selection")
                }
            }
        case .picked:
            if !runsOnFiles {
                return fileScopeOnlySetStepsBlocker
            }
            if workspace.fileScopeCounts.picked == 0 {
                return RunBlocker(label: "Give files five stars first — Media") {
                    workspace.page = .media
                    LuttySectionRegistry.open("media.library")
                }
            }
        case .shown:
            if !runsOnFiles {
                return fileScopeOnlySetStepsBlocker
            }
            if workspace.visibleMedia.isEmpty {
                return RunBlocker(label: "No shown files — Media › Filter") {
                    workspace.page = .media
                    LuttySectionRegistry.open("media.filter")
                }
            }
        case .unifyReel:
            if !automation.draft.hasUnifySteps {
                return RunBlocker(label: "No Reel steps — Record Reel Steps") {
                    LuttySectionRegistry.open("workflows.record")
                }
            }
        case .compositeProject:
            if !automation.draft.hasCompositeSteps {
                return RunBlocker(label: "No Composite steps — Record Composite Steps") {
                    LuttySectionRegistry.open("workflows.record")
                }
            }
        }
        return nil
    }

    private var fileScopeOnlySetStepsBlocker: RunBlocker {
        let allowedScopes = automation.allowedRunScopes(for: workspace.activeTabPolicy)
        if automation.draft.hasUnifySteps, allowedScopes.contains(.unifyReel) {
            return RunBlocker(label: "Only Reel steps — switch to Reel") {
                automation.runScope = .unifyReel
            }
        }
        if automation.draft.hasCompositeSteps, allowedScopes.contains(.compositeProject) {
            return RunBlocker(label: "Only Composite steps — switch to Composite project") {
                automation.runScope = .compositeProject
            }
        }
        return RunBlocker(label: "No file steps — Record Steps") {
            LuttySectionRegistry.open("workflows.record")
        }
    }

    private func executeCurrentScope(purpose: AutomationRunPurpose) {
        guard currentRunBlocker == nil, !automation.running else { return }
        if purpose == .apply && workflowModelPreflightReport.isFullyBlocked { return }
        automation.notePendingRunPurpose(purpose)
        switch automation.runScope {
        case .current:
            guard let url = workspace.selection else { return }
            automation.noteExternalWorkflowRunStarted()
            workspace.runAutomation(automation.draft, on: [url], purpose: purpose)
        case .selected:
            let urls = workspace.workflowTargets(for: .selected)
            guard !urls.isEmpty else { return }
            automation.noteExternalWorkflowRunStarted()
            workspace.runAutomation(automation.draft, on: urls, purpose: purpose)
        case .picked:
            let urls = workspace.workflowTargets(for: .picked)
            guard !urls.isEmpty else { return }
            automation.noteExternalWorkflowRunStarted()
            workspace.runAutomation(automation.draft, on: urls, purpose: purpose)
        case .shown:
            let urls = workspace.workflowTargets(for: .shown)
            guard !urls.isEmpty else { return }
            automation.noteExternalWorkflowRunStarted()
            workspace.runAutomation(automation.draft, on: urls, purpose: purpose)
        case .unifyReel:
            automation.noteExternalWorkflowRunStarted()
            if purpose == .apply { workspace.openUnifyTab() }
            workspace.runUnifyAutomation(automation.draft, purpose: purpose)
        case .compositeProject:
            automation.noteExternalWorkflowRunStarted()
            if purpose == .apply {
                workspace.openCompositeTab()
            }
            workspace.runCompositeAutomation(automation.draft, purpose: purpose)
        }
    }
}

/// Workflows inspector (`UX-108`, plan 57 E, plan 63, Plan 116 §2.2). The shared preview stage on the left shows the current source
/// media (or `WorkflowNodeCanvas` in Graph mode) above the shared tray. A pinned Run primary action header sits above
/// task-ordered disclosures: Workflow, Record Steps, Save, Library, and Last Run.
struct AutomationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var models: ModelStoreController
    var showsPinnedHeader: Bool = true
    @Environment(\.luttyStartingSectionState) private var startingState

    init(workspace: Workspace, automation: AutomationWorkspace, showsPinnedHeader: Bool = true) {
        self.workspace = workspace
        self.automation = automation
        self.showsPinnedHeader = showsPinnedHeader
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private var workflowsStartingSectionState: LuttyStartingSectionState {
        var state = startingState
        state.workflowsPreferredSectionID = automation.preferredStartingSectionID
        return state
    }

    var body: some View {
        Group {
            // section-inventory: header
            if showsPinnedHeader {
                WorkflowsPrimaryActionHeader(workspace: workspace, automation: automation)
            }

            LuttyDisclosure("Workflow", id: "workflows.workflow", detail: workflowDetail) {
                LuttySegments(
                    title: "Workflow View",
                    selection: $automation.viewMode,
                    choices: WorkflowViewMode.allCases.map { .init($0, $0.title) },
                    showsTitle: true,
                    symbol: { $0.symbol },
                    detail: { mode in
                        switch mode {
                        case .list: "Show workflow steps as an ordered list in the inspector."
                        case .graph: "Show and connect workflow nodes on the interactive canvas."
                        }
                    }
                )
                .paletteTarget(.workflowGraph)
                draftHeader
                recordingStatus
                if automation.viewMode == .list {
                    if automation.draft.hasBranchingGraph {
                        graphListTree
                        let graphNodes = automation.draft.effectiveGraph.nodes
                        if !graphNodes.contains(where: { if case .audioMatch = $0.kind { return true }; return false }) {
                            audioMatchSteps
                        }
                        if !graphNodes.contains(where: { if case .unify = $0.kind { return true }; return false }) {
                            unifySteps
                        }
                        if !graphNodes.contains(where: { if case .composite = $0.kind { return true }; return false }) {
                            compositeSteps
                        }
                    } else {
                        steps
                        audioMatchSteps
                        unifySteps
                        compositeSteps
                    }
                } else {
                    graphModeSummary
                }
            }
            .paletteTarget(.workflowSteps)
            if automation.viewMode == .graph {
                LuttyDisclosure(nodeInspectorSectionTitle, id: "workflows.nodeInspector", detail: selectedNodeDetail,
                                revealed: automation.selectedNodeID != nil) {
                    WorkflowNodeInspectorView(workspace: workspace, automation: automation)
                }
                LuttyDisclosure("Node Palette", id: "workflows.nodePalette") {
                    WorkflowNodePaletteView(workspace: workspace, automation: automation)
                }
            }
            // A tutorial step on a control inside a section holds that section open.
            LuttyDisclosure("Record Steps", id: "workflows.record", detail: recordDetail,
                            revealed: tutorials.expected == .record) { recording }
            LuttyDisclosure("Save", id: "workflows.save", detail: saveDetail,
                            revealed: tutorials.expected == .saveWorkflow) { saving }
            LuttyDisclosure("Library", id: "workflows.library", detail: libraryDetail) { library }
            LuttyDisclosure("Last Run", id: "workflows.lastRun", detail: lastRunDetail) {
                lastRunContent
            }
            .paletteTarget(.workflowLastRun)
        }
        .foregroundStyle(LuttyTheme.primary)
        .environment(\.luttyStartingSectionState, workflowsStartingSectionState)
        .onAppear {
            if automation.onGraphDraftMutated == nil {
                let ws = workspace
                automation.onGraphDraftMutated = { [weak ws] in
                    ws?.lastCommandNotice = nil
                }
            }
            automation.clampRunScope(for: workspace.activeTabPolicy)
        }
        .onChange(of: workspace.activeTabPolicy) { _, policy in
            automation.clampRunScope(for: policy)
        }
        .task {
            await models.refreshIfNeeded()
        }
    }

    private var workflowDetail: String? {
        let count = automation.draft.actionableCount
        if count == 0 { return "Empty" }
        let unit = count == 1 ? "step" : "steps"
        if automation.draft.hasBranchingGraph {
            return "Branched · \(count) \(unit)"
        }
        return "\(count) \(unit)"
    }

    private var recordDetail: String? {
        guard isRecording else { return nil }
        let captured = max(automation.recordingCapturedCount, automation.draft.actionableCount)
        return "Recording · \(captured)"
    }

    private var saveDetail: String? {
        guard automation.loaded, automation.draft.actionableCount > 0 else { return nil }
        return automation.unsaved ? "Unsaved changes" : "Saved"
    }

    private var libraryDetail: String? {
        automation.saved.isEmpty ? nil : "\(automation.saved.count) saved"
    }

    private var nodeInspectorSectionTitle: String {
        guard let id = automation.selectedNodeID,
              let node = automation.draft.effectiveGraph.node(id: id) else {
            return "Node Inspector"
        }
        return node.inspectorMastheadTitle
    }

    private var selectedNodeDetail: String? {
        guard let id = automation.selectedNodeID,
              let node = automation.draft.effectiveGraph.node(id: id) else { return nil }
        return node.enabled ? nil : "Skipped"
    }

    private var lastRunDetail: String? {
        automation.lastRunHeaderDetail
    }

    // MARK: Workflow section

    private var draftHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Workflow Name", text: Binding(get: { automation.draft.name }, set: automation.rename))
                    .font(LuttyTheme.sectionFont)
                    .frame(maxWidth: .infinity)
                    .disabled(!automation.canEdit)
                    .accessibilityLabel("Workflow name")
                    .optionTooltip("Workflow Name", detail: "Click to rename this workflow.")
                if automation.unsaved {
                    LuttyPill("Unsaved", tint: LuttyTheme.secondary)
                }
                if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
            }
            if automation.draft.actionableCount == 0 {
                Text("No steps yet — press Record Steps, edit the current file on any tab, then Pause here.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.workflows.empty")
            } else {
                Text(stepSummary)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.workflows.draft")
    }

    private var stepSummary: String {
        let draft = automation.draft
        var parts: [String] = []
        if draft.hasBranchingGraph {
            let graph = draft.effectiveGraph
            let nodeCount = graph.nodes.count(where: { !$0.isInput })
            let branchCount = graph.nodes.count(where: { node in
                switch node.kind {
                case .ifElse, .switchRoute, .filter: true
                default: false
                }
            })
            parts.append("Branched graph: \(nodeCount) \(nodeCount == 1 ? "node" : "nodes")")
            if branchCount > 0 {
                parts.append("\(branchCount) \(branchCount == 1 ? "branch" : "branches")")
            }
        } else {
            parts.append("\(draft.steps.count) \(draft.steps.count == 1 ? "step" : "steps") for each file")
        }
        if !draft.audioMatch.isEmpty {
            parts.append("\(draft.audioMatch.count) Match Audio \(draft.audioMatch.count == 1 ? "step" : "steps")")
        }
        if !draft.unify.isEmpty {
            parts.append("\(draft.unify.count) Reel \(draft.unify.count == 1 ? "step" : "steps")")
        }
        if !draft.composite.isEmpty {
            parts.append("\(draft.composite.count) Composite \(draft.composite.count == 1 ? "step" : "steps")")
        }
        if draft.requiresVideo { parts.append("needs video") }
        return parts.joined(separator: ", ")
    }

    /// What is being recorded. Pause sits in the inspector, in the recording badge and in the File menu.
    @ViewBuilder private var recordingStatus: some View {
        if let asset = automation.recordingAsset {
            Label("Recording Steps on \(asset.lastPathComponent)", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.live)
                .lineLimit(1)
        } else if automation.recordingUnify {
            Label("Recording Reel Steps", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.live)
                .lineLimit(1)
        } else if automation.recordingComposite {
            Label("Recording Composite Steps", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.live)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var graphModeSummary: some View {
        let graph = automation.draft.effectiveGraph
        let nonInput = graph.nodes.count(where: { !$0.isInput })
        LuttyRowNote("Editing in Graph mode (\(nonInput) \(nonInput == 1 ? "node" : "nodes"), \(graph.edges.count) \(graph.edges.count == 1 ? "wire" : "wires")). Press Esc or switch to List to return.")
    }

    @ViewBuilder private var graphListTree: some View {
        let items = automation.draft.effectiveGraph.listTreeProjection()
        let styleTitles = workspace.workflowStyleTitles
        if !items.isEmpty {
            LuttyGroupLabel("Workflow Graph")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    Button {
                        automation.selectedNodeID = item.nodeID
                        automation.viewMode = .graph
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if let badge = item.branchBadge {
                                    LuttyPill(badge, tint: branchPillColor(port: item.branchPort, badge: badge))
                                }
                                Text(item.isMergeReference ? "→ \(item.node.displayTitle)" : item.node.displayTitle)
                                    .font(LuttyTheme.bodyFont.weight(.medium))
                                    .foregroundStyle(item.node.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if !item.node.enabled {
                                    Text("Skipped")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                }
                            }
                            if !item.isMergeReference {
                                Text(item.node.parameterSummary(availableStyleTitles: styleTitles))
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(LuttyTheme.rowSpacing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, CGFloat(min(item.depth, 4) * 14))
                    .opacity(item.node.enabled ? 1 : 0.65)
                }
            }
        }
    }

    private func branchPillColor(port: WorkflowPort?, badge: String) -> Color {
        if badge == "Unconnected" { return LuttyTheme.secondary }
        if badge == "Merge" { return LuttyTheme.accent }
        switch port {
        case .trueBranch: return LuttyTheme.success
        case .falseBranch: return LuttyTheme.warning
        case .elseBranch: return LuttyTheme.secondary
        case .route, .out, .in, nil:
            return LuttyTheme.accent
        }
    }

    @ViewBuilder private var steps: some View {
        let steps = automation.draft.steps
        if !steps.isEmpty {
            LuttyGroupLabel("Each file", detail: "\(steps.count)")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title, markers: {
                    if step.requiresVideo { videoMarker }
                }, menu: {
                    stepActionsMenu(
                        title: step.title,
                        index: index,
                        count: steps.count,
                        canRecordAfter: workspace.selection != nil && !automation.running,
                        onRecordAfter: { beginRecording(at: index + 1) },
                        onMoveUp: { automation.move(step.id, by: -1) },
                        onMoveDown: { automation.move(step.id, by: 1) },
                        onDelete: { automation.remove(step.id) }
                    )
                })
            }
        }
    }

    /// Match Audio steps replay their recorded audio settings across the files a run targets, after the grade steps
    /// apply to each file. Nothing is measured again.
    @ViewBuilder private var audioMatchSteps: some View {
        let steps = automation.draft.audioMatch
        if !steps.isEmpty {
            LuttyDisclosure("Match Audio", id: "workflows.steps.audioMatch", detail: "\(steps.count)", level: .group) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    stepRow(
                        index: index,
                        title: step.title,
                        subtitle: "\(step.mode.title) · \(step.entries.count) \(step.entries.count == 1 ? "clip" : "clips")",
                        menu: {
                            stepActionsMenu(
                                title: step.title,
                                index: index,
                                count: steps.count,
                                onMoveUp: { automation.move(step.id, by: -1) },
                                onMoveDown: { automation.move(step.id, by: 1) },
                                onDelete: { automation.remove(step.id) }
                            )
                        },
                        inlineAccessory: {
                            LuttyPicker("Missing Clips", selection: Binding(get: { step.missingTargetPolicy }, set: { policy in
                                            automation.setAudioMatchPolicy(step.id, policy: policy)
                                        }),
                                        choices: AutomationAudioMatchStep.MissingTargetPolicy.allCases.map {
                                            .init($0, $0 == .fail ? "Fail on Missing" : "Skip Missing")
                                        }, showsTitle: false)
                                .fixedSize()
                                .accessibilityIdentifier("lutty.workflows.audioMatchPolicy")
                                .optionTooltip("Missing Clips", detail: "Fail on Missing stops the run when a recorded clip "
                                               + "or a run’s clip has no match. Skip Missing leaves those clips unchanged.")
                        }
                    )
                }
            }
        }
    }

    /// Reel steps replay on the Reel after the grade steps apply to each file.
    @ViewBuilder private var unifySteps: some View {
        let steps = automation.draft.unify
        if !steps.isEmpty {
            LuttyDisclosure("Reel", id: "workflows.steps.unify", detail: "\(steps.count)", level: .group) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    stepRow(index: index, title: step.title, markers: {
                        if step.namesFiles { recordedMediaMarker }
                    }, menu: {
                        stepActionsMenu(
                            title: step.title,
                            index: index,
                            count: steps.count,
                            canRecordAfter: !automation.running && workspace.activeTabPolicy.isVisible(.unify),
                            onRecordAfter: { beginUnifyRecording(at: index + 1) },
                            onMoveUp: { automation.move(step.id, by: -1) },
                            onMoveDown: { automation.move(step.id, by: 1) },
                            onDelete: { automation.remove(step.id) }
                        )
                    })
                }
            }
        }
    }

    /// Composite steps replay onto Record › Composite's active project.
    @ViewBuilder private var compositeSteps: some View {
        let steps = automation.draft.composite
        if !steps.isEmpty {
            LuttyDisclosure("Composite", id: "workflows.steps.composite", detail: "\(steps.count)", level: .group) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    stepRow(index: index, title: step.title, menu: {
                        stepActionsMenu(
                            title: step.title,
                            index: index,
                            count: steps.count,
                            canRecordAfter: !automation.running && workspace.activeTabPolicy.isVisible(.composite),
                            onRecordAfter: { beginCompositeRecording(at: index + 1) },
                            onMoveUp: { automation.move(step.id, by: -1) },
                            onMoveDown: { automation.move(step.id, by: 1) },
                            onDelete: { automation.remove(step.id) }
                        )
                    })
                }
            }
        }
    }

    private var videoMarker: some View {
        Image(systemName: "film")
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityLabel("Requires video")
            .optionTooltip("Requires Video", detail: "This step needs a video. A photo can’t run it.")
    }

    private var recordedMediaMarker: some View {
        Image(systemName: "photo.on.rectangle")
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityLabel("Uses recorded media")
            .optionTooltip("Uses Recorded Media", detail: "This step sets the reel to the files it recorded.")
    }

    private func stepActionsMenu(
        title: String,
        index: Int,
        count: Int,
        canRecordAfter: Bool = false,
        onRecordAfter: (() -> Void)? = nil,
        onMoveUp: @escaping () -> Void,
        onMoveDown: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        LuttyIconMenu(
            title: "Actions for \(title)",
            systemImage: "ellipsis",
            detail: "Reorder, insert after, or delete this step."
        ) {
            if let onRecordAfter {
                Button {
                    onRecordAfter()
                } label: {
                    Label("Record Steps After Step", systemImage: "record.circle")
                }
                .disabled(!canRecordAfter)
                Divider()
            }
            Button(action: onMoveUp) {
                Label("Move Step Up", systemImage: "arrow.up")
            }
            .disabled(index == 0)
            Button(action: onMoveDown) {
                Label("Move Step Down", systemImage: "arrow.down")
            }
            .disabled(index >= count - 1)
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("Delete Step", systemImage: "trash")
            }
        }
    }

    /// Compact step card with a single trailing `⋯` menu (`A5-08`) and optional inline accessory (Match Audio policy).
    private func stepRow<Markers: View, MenuContent: View, InlineAccessory: View>(
        index: Int,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder markers: () -> Markers = { EmptyView() },
        @ViewBuilder menu: () -> MenuContent,
        @ViewBuilder inlineAccessory: () -> InlineAccessory = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text("\(index + 1).")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(2)
                    if let subtitle {
                        Text(subtitle)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                markers()
                menu()
            }
            if InlineAccessory.self != EmptyView.self {
                inlineAccessory()
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .disabled(!automation.canEdit)
        // Every row has the same step controls, so the row names the step they act on.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(index + 1), \(title)")
    }

    // MARK: Last Run section

    @ViewBuilder private var lastRunContent: some View {
        if automation.message == nil && automation.report.isEmpty {
            LuttyRowNote("No runs yet.")
        } else {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if !automation.report.isEmpty {
                    let failed = automation.report.filter { $0.error != nil }.count
                    let filtered = automation.report.filter(\.filteredOut).count
                    let done = automation.report.count - failed - filtered
                    let parts = [
                        "\(done) done",
                        filtered > 0 ? "\(filtered) filtered" : nil,
                        failed > 0 ? "\(failed) failed" : nil,
                    ].compactMap { $0 }
                    Text(parts.joined(separator: ", "))
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                if let message = automation.message {
                    Text(message)
                        .font(LuttyTheme.bodyFont)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !automation.report.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(automation.report) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Image(systemName: item.error != nil ? "exclamationmark.circle" : (item.filteredOut ? "line.3.horizontal.decrease.circle" : "checkmark.circle"))
                                        .foregroundStyle(item.error != nil ? LuttyTheme.error : (item.filteredOut ? LuttyTheme.warning : LuttyTheme.secondary))
                                        .accessibilityLabel(item.error != nil ? "Failed" : (item.filteredOut ? "Filtered out" : "Done"))
                                    Text(item.id.lastPathComponent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .optionTooltip(item.id.lastPathComponent, detail: item.id.deletingLastPathComponent().path)
                                }
                                if let routeSummary = item.routeSummary, !routeSummary.isEmpty {
                                    Text(routeSummary)
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .padding(.leading, 20)
                                }
                                if !item.scheduledExports.isEmpty {
                                    HStack(spacing: 4) {
                                        Text("Routed exports:")
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                        ForEach(Array(item.scheduledExports.enumerated()), id: \.offset) { _, presetID in
                                            LuttyPill(workspace.exportPresetTitle(for: presetID), tint: LuttyTheme.accent)
                                        }
                                    }
                                    .padding(.leading, 20)
                                }
                                if let error = item.error {
                                    Text(FailureText.plain(error))
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.leading, 20)
                                }
                            }
                            .font(LuttyTheme.secondaryFont)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.workflows.results")
        }
    }

    // MARK: Inspector

    /// The draft's saved workflow, or nil for a new draft that has not been saved.
    private var savedDraftID: UUID? {
        automation.saved.contains(where: { $0.id == automation.draft.id }) ? automation.draft.id : nil
    }

    private var isRecording: Bool {
        automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite
    }

    private var libraryLocked: Bool { !automation.canEdit || automation.unsaved || automation.running }

    /// Why the shared workflow controls are busy, or nil when they are free.
    private var busyReason: String? {
        guard automation.loaded else { return nil }
        if automation.running { return "Wait for the running workflow to finish." }
        if isRecording { return "Pause recording first." }
        if !automation.canEdit { return "Wait for the workflow to finish saving or processing steps." }
        return nil
    }

    // Library: the saved workflows, New and Import.

    @ViewBuilder private var library: some View {
        if !automation.loaded {
            ProgressView("Loading workflows…").controlSize(.small)
        } else {
            if !automation.canWriteLibrary {
                LuttyRowNote(automation.libraryLoadError ?? automation.message
                             ?? "Could not read the workflow library. Changes cannot be saved.")
            }
            if let removed = automation.lastRemovedWorkflow {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    Text("Removed “\(removed.name)”.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    LuttyIconButton(title: "Undo", systemImage: "arrow.uturn.backward",
                                    detail: "Puts “\(removed.name)” back in the library.", showsTitle: true,
                                    action: automation.undoRemoveSaved)
                        .disabled(!automation.canEdit)
                        .accessibilityIdentifier("lutty.workflows.undoRemove")
                }
            }
            if automation.saved.isEmpty {
                LuttyRowNote("No saved workflows yet. Record edits on one file, save them, then run them on other files.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(automation.saved) { savedRow($0) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Saved workflows")
                .accessibilityIdentifier("lutty.workflows.list")
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyIconButton(title: "New", systemImage: "plus", detail: "Start a new, empty workflow.",
                                showsTitle: true) { automation.select(nil) }
                    .disabled(libraryLocked)
                LuttyTitleMenu(
                    "Template",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    detail: "Create a branched workflow from a curated starter template.",
                    accessibilityLabel: "New from Template"
                ) {
                    ForEach(WorkflowGraph.starterTemplates()) { template in
                        Button(template.name) {
                            automation.createFromTemplate(template)
                        }
                    }
                }
                .fixedSize()
                .disabled(libraryLocked)
                LuttyIconButton(title: "Import…", systemImage: "square.and.arrow.down",
                                detail: "Add a workflow file to the saved workflows.", showsTitle: true,
                                action: importWorkflow)
                    .disabled(libraryLocked)
            }
            if let reason = busyReason ?? (automation.unsaved
                ? "Save or revert this workflow before opening another or importing." : nil) {
                LuttyRowNote(reason)
            }
        }
    }

    private func savedRow(_ workflow: AutomationWorkflow) -> some View {
        let open = automation.draft.id == workflow.id
        let details = savedDetails(workflow)
        return LuttyListRow(isSelected: open, action: {
            if !open { automation.select(workflow.id) }
        }) {
            HStack(spacing: 10) {
                Image(systemName: Page.automation.icon)
                    .foregroundStyle(open ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workflow.name)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .lineLimit(2)
                    Text(details.joined(separator: " · "))
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if open {
                    Image(systemName: "checkmark")
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(!open && libraryLocked)
        .accessibilityLabel(workflow.name)
        .accessibilityValue(details.joined(separator: ", "))
        .accessibilityAddTraits(open ? .isSelected : [])
    }

    /// A saved workflow's size and what it needs, and where it is in use.
    private func savedDetails(_ workflow: AutomationWorkflow) -> [String] {
        var parts: [String] = []
        if workflow.hasBranchingGraph {
            let nodeCount = workflow.effectiveGraph.nodes.count(where: { !$0.isInput })
            parts.append("Branched · \(nodeCount) \(nodeCount == 1 ? "node" : "nodes")")
        } else {
            let count = workflow.actionableCount
            parts.append("\(count) \(count == 1 ? "step" : "steps")")
        }
        if workflow.requiresVideo { parts.append("Needs video") }
        if workflow.hasAudioMatchSteps { parts.append("Match Audio") }
        if workflow.hasUnifySteps { parts.append("Reel") }
        if workflow.hasCompositeSteps { parts.append("Composite") }
        if automation.draft.id == workflow.id { parts.append(automation.unsaved ? "Open, edited" : "Open") }
        return parts
    }

    // Record Steps: on the current file, at start, on the Reel, or on Composite; and Pause (`O-19`).

    private var canRecordFile: Bool { workspace.selection != nil && automation.canEdit && !automation.running }

    @ViewBuilder private var recording: some View {
        if isRecording {
            HStack(spacing: 8) {
                LuttyIconButton(title: "Pause Recording Steps", systemImage: "pause.fill",
                                detail: "Stop recording edits into this workflow.",
                                prominent: true, showsTitle: true, action: workspace.pauseWorkflowRecording)
                if automation.recordingUnify {
                    LuttyIconButton(title: "Open Reel", systemImage: Page.unify.icon,
                                    detail: "Switch to Reel to record reel edits.",
                                    showsTitle: true) {
                        workspace.openUnifyTab()
                    }
                } else if automation.recordingComposite {
                    LuttyIconButton(title: "Open Composite", systemImage: Page.record.icon,
                                    detail: "Switch to Composite to record layout edits.",
                                    showsTitle: true) {
                        workspace.openCompositeTab()
                    }
                }
            }
            LuttyRowNote("Recording continues on every tab. Pause it here, from the info area, or from Lutty Tools ▸ Pause Recording Steps.")
        } else {
            let reason = busyReason ?? (workspace.selection == nil
                ? "Show a photo or video in the preview to record edits on it." : nil)
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyIconButton(title: "Record Steps", systemImage: "record.circle",
                                detail: reason ?? "Record your edits to the current file as steps, on any tab. New "
                                    + "steps go after the existing ones.",
                                // One filled button at a time: this one until there is something to apply.
                                prominent: automation.draft.actionableCount == 0, showsTitle: true) { beginRecording() }
                    .disabled(!canRecordFile)
                    .tutorialTarget(.record)
                if !automation.draft.steps.isEmpty {
                    LuttyIconButton(title: "Record Steps at Start", systemImage: "arrow.up.to.line",
                                    detail: reason ?? "Record your edits to the current file as steps before the "
                                        + "existing ones.") { beginRecording(at: 0) }
                        .disabled(!canRecordFile)
                }
            }
            if let reason { LuttyRowNote(reason) }

            if workspace.activeTabPolicy.isVisible(.unify) {
                VStack(alignment: .leading, spacing: 4) {
                    LuttyIconButton(title: "Record Reel Steps", systemImage: Page.unify.icon,
                                    detail: busyReason ?? "Open Reel and record changes to the reel’s media, order, style "
                                        + "and options as steps.",
                                    showsTitle: true) {
                        beginUnifyRecording()
                    }
                    .disabled(!automation.canEdit || automation.running)
                    .accessibilityIdentifier("lutty.workflows.recordUnifySteps")
                    Text("For reel order and style changes in Reel")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if workspace.activeTabPolicy.isVisible(.composite) {
                LuttyIconButton(title: "Record Composite Steps", systemImage: Page.record.icon,
                                detail: busyReason ?? "Open Composite and record layout, audio and title changes as steps.",
                                showsTitle: true) {
                    beginCompositeRecording()
                }
                .disabled(!automation.canEdit || automation.running)
                .accessibilityIdentifier("lutty.workflows.recordCompositeSteps")
            }
        }
    }

    // Save: Save and Manage… with unified disabled reasons (`UX-108`, `UXP-9`, Plan 116 §2.2).

    @ViewBuilder private var saving: some View {
        let exportAvail = automation.manageExportAvailability
        let revertAvail = automation.manageRevertAvailability
        let removeAvail = automation.manageRemoveAvailability

        HStack(spacing: 8) {
            LuttyIconButton(title: "Save", systemImage: "checkmark", detail: "Save this workflow to the library.",
                            showsTitle: true, action: workspace.saveWorkflow)
                .disabled(!automation.canEdit || !automation.unsaved || automation.draft.actionableCount == 0)
                .tutorialTarget(.saveWorkflow)
            if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            LuttyIconMenu(title: "Manage…", systemImage: "ellipsis.circle",
                          detail: automation.manageUnsavedReason ?? "Export this workflow as a file, revert unsaved changes or remove it.") {
                if let unsavedReason = automation.manageUnsavedReason {
                    Text(unsavedReason)
                    Divider()
                }
                Button("Export Workflow…", action: exportWorkflow)
                    .disabled(exportAvail.isDisabled)
                    .help(exportAvail.disabledReason ?? "Export this workflow as a portable file.")
                Button("Revert Unsaved Changes", action: automation.revert)
                    .disabled(revertAvail.isDisabled)
                    .help(revertAvail.disabledReason ?? "Discard unsaved edits to this workflow.")
                Divider()
                Button("Remove Saved Workflow", role: .destructive) { automation.removeSaved(automation.draft.id) }
                    .disabled(removeAvail.isDisabled)
                    .help(removeAvail.disabledReason ?? "Remove this saved workflow from the library.")
            }
        }

        if let reason = saveReason {
            LuttyRowNote(reason)
        }
    }

    private var saveReason: String? {
        guard automation.loaded, automation.draft.actionableCount > 0 else { return nil }
        guard automation.unsaved else { return nil }
        if isRecording { return "Pause recording to save." }
        return "This workflow has unsaved changes."
    }

    private func beginRecording(at index: Int? = nil) {
        if let selected = workspace.selection { workspace.beginWorkflowRecording(on: selected, at: index) }
    }

    private func beginUnifyRecording(at index: Int? = nil) {
        automation.beginUnify(at: index)
        if automation.recordingUnify { workspace.openUnifyTab() }
    }

    private func beginCompositeRecording(at index: Int? = nil) {
        automation.beginComposite(at: index)
        if automation.recordingComposite {
            workspace.openCompositeTab()
        }
    }

    private func importWorkflow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let recipe = try? SpatialRecipe.read(url) {
            guard workspace.activeProject?.kind == .mediaEdit, workspace.activeProject?.isReadOnly == false,
                  !workspace.isCaptureSession, !workspace.projectSession.isTransitioning else {
                let alert = NSAlert()
                alert.messageText = "Open an editable Photo & Video project to replay this 3D recipe."
                alert.runModal()
                return
            }
            workspace.showProject3D([])
            workspace.spatial.replay(recipe)
        } else {
            automation.importWorkflow(from: url)
        }
    }

    private func exportWorkflow() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = automation.draft.name.replacingOccurrences(of: "/", with: "-") + ".lutty-workflow.json"
        if panel.runModal() == .OK, let url = panel.url { automation.exportWorkflow(to: url) }
    }
}

struct AutomationRunReport: View {
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        if let message = automation.message {
            Text(message).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !automation.report.isEmpty {
            LuttyDisclosure("Results", id: "workflows.results", detail: "\(automation.report.count)",
                            level: .group, defaultExpanded: false) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(automation.report) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: item.error != nil ? "exclamationmark.circle" : (item.filteredOut ? "line.3.horizontal.decrease.circle" : "checkmark.circle"))
                                    .foregroundStyle(item.error != nil ? LuttyTheme.error : (item.filteredOut ? LuttyTheme.warning : LuttyTheme.secondary))
                                    .accessibilityLabel(item.error != nil ? "Failed" : (item.filteredOut ? "Filtered out" : "Done"))
                                Text(item.id.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                if let error = item.error {
                                    Text(FailureText.plain(error)).foregroundStyle(LuttyTheme.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let routeSummary = item.routeSummary, !routeSummary.isEmpty {
                                Text(routeSummary)
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .padding(.leading, 18)
                            }
                            if !item.scheduledExports.isEmpty {
                                Text("Exports: " + item.scheduledExports.joined(separator: ", "))
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.accent)
                                    .padding(.leading, 18)
                            }
                        }
                        .font(LuttyTheme.secondaryFont)
                    }
                }
            }
        }
    }
}

enum AutomationRunPurpose: Equatable, Sendable {
    case preview, apply
}
