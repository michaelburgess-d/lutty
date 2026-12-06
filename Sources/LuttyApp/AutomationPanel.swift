import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Workflows inspector (plan 57 E). The shared preview stage on the left shows the current source media above the
/// shared tray. The inspector holds every workflow control in collapsible sections: Workflow (name and steps),
/// Last Run, Library, Record, Save and Run.
struct AutomationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace, automation: AutomationWorkspace) {
        self.workspace = workspace
        self.automation = automation
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        Group {
            LuttyDisclosure("Workflow", id: "workflows.workflow", detail: workflowDetail) {
                LuttySegments(
                    title: "Workflow View",
                    selection: $automation.viewMode,
                    choices: WorkflowViewMode.allCases.map { .init($0, $0.title) },
                    showsTitle: true,
                    symbol: { $0.symbol }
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
                LuttyDisclosure("Node Inspector", id: "workflows.nodeInspector", detail: selectedNodeDetail,
                                revealed: automation.selectedNodeID != nil) {
                    WorkflowNodeInspectorView(workspace: workspace, automation: automation)
                }
                LuttyDisclosure("Node Palette", id: "workflows.nodePalette") {
                    WorkflowNodePaletteView(workspace: workspace, automation: automation)
                }
            }
            LuttyDisclosure("Last Run", id: "workflows.lastRun", detail: lastRunDetail) {
                lastRunContent
            }
            .paletteTarget(.workflowLastRun)
            // A tutorial step on a control inside a section holds that section open.
            LuttyDisclosure("Library", id: "workflows.library") { library }
            LuttyDisclosure("Record", id: "workflows.record", revealed: tutorials.expected == .record) { recording }
            LuttyDisclosure("Save", id: "workflows.save", revealed: tutorials.expected == .saveWorkflow) { saving }
            LuttyDisclosure("Run", id: "workflows.run", revealed: tutorials.expected == .runWorkflow) { runControls }
        }
        .foregroundStyle(LuttyTheme.primary)
    }

    private var workflowDetail: String? {
        if isRecording { return "Recording" }
        let count = automation.draft.actionableCount
        if automation.draft.hasBranchingGraph {
            return count > 0 ? "Branched · \(count)" : "Branched"
        }
        return count > 0 ? "\(count)" : nil
    }

    private var selectedNodeDetail: String? {
        guard let id = automation.selectedNodeID,
              let node = automation.draft.effectiveGraph.node(id: id) else { return nil }
        return node.displayTitle
    }

    private var lastRunDetail: String? {
        if !automation.report.isEmpty { return "\(automation.report.count)" }
        return automation.message != nil ? "Notice" : nil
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
                if automation.unsaved {
                    Text("Unsaved")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background { Capsule().strokeBorder(LuttyTheme.divider) }
                }
                if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
            }
            Text(stepSummary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
            parts.append("\(draft.unify.count) Unify \(draft.unify.count == 1 ? "step" : "steps")")
        }
        if !draft.composite.isEmpty {
            parts.append("\(draft.composite.count) Composite \(draft.composite.count == 1 ? "step" : "steps")")
        }
        if draft.requiresVideo { parts.append("needs video") }
        if let id = savedDraftID, automation.batchWorkflowID == id { parts.append("chosen in Batch") }
        return parts.joined(separator: ", ")
    }

    /// What is being recorded. Pause sits in the inspector, in the recording badge and in the Lutty Tools menu.
    @ViewBuilder private var recordingStatus: some View {
        if let asset = automation.recordingAsset {
            Label("Recording edits on \(asset.lastPathComponent)", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(.red)
                .lineLimit(1)
        } else if automation.recordingUnify {
            Label("Recording Unify changes", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(.red)
                .lineLimit(1)
        } else if automation.recordingComposite {
            Label("Recording Composite changes", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var graphModeSummary: some View {
        let graph = automation.draft.effectiveGraph
        let nonInput = graph.nodes.count(where: { !$0.isInput })
        let targets = workspace.workflowDryRunTargets.count
        VStack(alignment: .leading, spacing: 8) {
            note("Editing in Graph view (\(nonInput) \(nonInput == 1 ? "node" : "nodes"), \(graph.edges.count) \(graph.edges.count == 1 ? "wire" : "wires")). Switch to List to restore the full media preview.")
            HStack(spacing: 8) {
                LuttyIconButton(
                    title: automation.dryRunRunning ? "Previewing…" : "Preview Flow (\(targets))",
                    systemImage: "play.circle",
                    detail: "Run a non-destructive dry run across the active media selection.",
                    prominent: true,
                    showsTitle: true
                ) {
                    workspace.runWorkflowDryRun()
                }
                .disabled(targets == 0 || automation.dryRunRunning)

                LuttyIconButton(
                    title: "Tidy Layout",
                    systemImage: "rectangle.3.group",
                    detail: "Arrange nodes left-to-right automatically.",
                    showsTitle: true
                ) {
                    automation.tidyGraphLayout()
                }
                .disabled(!automation.canEdit || automation.running)
            }
        }
    }

    @ViewBuilder private var graphListTree: some View {
        let items = automation.draft.effectiveGraph.listTreeProjection()
        let styleTitles = workspace.workflowStyleTitles
        if items.isEmpty {
            emptyDraft
        } else {
            sectionHeading("Workflow Graph")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    Button {
                        automation.selectedNodeID = item.nodeID
                        automation.viewMode = .graph
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if let badge = item.branchBadge {
                                    Text(badge)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(branchPillColor(port: item.branchPort, badge: badge))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background {
                                            Capsule().fill(branchPillColor(port: item.branchPort, badge: badge).opacity(0.16))
                                        }
                                }
                                Text(item.isMergeReference ? "→ \(item.node.displayTitle)" : item.node.displayTitle)
                                    .font(LuttyTheme.bodyFont.weight(.medium))
                                    .foregroundStyle(item.node.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if !item.node.enabled {
                                    Text("Bypassed")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                }
                            }
                            if !item.isMergeReference {
                                Text(item.node.parameterSummary(availableStyleTitles: styleTitles))
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(8)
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
        if badge == "Merge" { return .purple }
        switch port {
        case .trueBranch: return .green
        case .falseBranch: return .orange
        case .elseBranch: return .purple
        case .route(let idx):
            let palette: [Color] = [.cyan, .mint, .yellow, .pink, .indigo, .teal]
            return palette[idx % palette.count]
        case .out, .in, nil:
            return LuttyTheme.accent
        }
    }

    @ViewBuilder private var steps: some View {
        let steps = automation.draft.steps
        if automation.draft.actionableCount == 0 {
            emptyDraft
        } else if !steps.isEmpty {
            sectionHeading("Each file")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title, markers: {
                    if step.requiresVideo { videoMarker }
                }, actions: {
                    Spacer(minLength: 0)
                    stepButton("Record After Step", icon: "record.circle") { beginRecording(at: index + 1) }
                        .disabled(workspace.selection == nil || automation.running)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
                })
            }
        }
    }

    /// Match Audio steps replay their recorded audio settings across the files a run targets, after the grade steps
    /// apply to each file. Nothing is measured again.
    @ViewBuilder private var audioMatchSteps: some View {
        let steps = automation.draft.audioMatch
        if !steps.isEmpty {
            sectionHeading("Match Audio")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title,
                        subtitle: "\(step.mode.title) · \(step.entries.count) \(step.entries.count == 1 ? "clip" : "clips")",
                        actions: {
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
                    Spacer(minLength: 0)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
                })
            }
        }
    }

    /// Unify steps replay on the Unify reel after the grade steps apply to each file.
    @ViewBuilder private var unifySteps: some View {
        let steps = automation.draft.unify
        if !steps.isEmpty {
            sectionHeading("Unify reel")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title, markers: {
                    if step.namesFiles { recordedMediaMarker }
                }, actions: {
                    Spacer(minLength: 0)
                    stepButton("Record After Step", icon: "record.circle") { beginUnifyRecording(at: index + 1) }
                        .disabled(automation.running)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
                })
            }
        }
    }

    /// Composite steps replay onto Record › Composite's active project.
    @ViewBuilder private var compositeSteps: some View {
        let steps = automation.draft.composite
        if !steps.isEmpty {
            sectionHeading("Composite")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title) {
                    stepButton("Record After Step", icon: "record.circle") { beginCompositeRecording(at: index + 1) }
                        .disabled(automation.running)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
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

    private var emptyDraft: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: Page.automation.icon).font(.system(size: 24)).foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(isRecording
                 ? "Make your edits on any tab. Each one appears here as a step. Pause recording to review them."
                 : workspace.selection == nil
                 ? "Show a photo or video in the preview, then press Record below to record a workflow."
                 : "Press Record below, or choose Record Workflow in the Lutty Tools menu, then edit the "
                    + "current file. Pause to review its steps here.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lutty.workflows.empty")
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    /// Compact two-row step card sized for the 304 pt inspector width: index, title, subtitle and capability markers
    /// on top; per-step policy picker and reorder/delete controls below.
    private func stepRow<Markers: View, Actions: View>(
        index: Int, title: String, subtitle: String? = nil,
        @ViewBuilder markers: () -> Markers = { EmptyView() },
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(index + 1).")
                    .font(LuttyTheme.bodyFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(LuttyTheme.bodyFont.weight(.medium))
                        .lineLimit(2)
                    if let subtitle {
                        Text(subtitle)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                markers()
            }
            HStack(spacing: 6) {
                actions()
            }
        }
        .padding(10)
        .background { LuttyTheme.optionSurface(selected: false) }
        .disabled(!automation.canEdit)
        // Every row has the same step controls, so the row names the step they act on.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(index + 1), \(title)")
    }

    private func stepButton(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        LuttyIconButton(title: title, systemImage: icon, action: perform)
    }

    // MARK: Last Run section

    @ViewBuilder private var lastRunContent: some View {
        if automation.message == nil && automation.report.isEmpty {
            note("Run a workflow to see its summary and per-file results here.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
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
                                        .foregroundStyle(item.error != nil ? Color.yellow : (item.filteredOut ? Color.orange : LuttyTheme.secondary))
                                        .accessibilityLabel(item.error != nil ? "Failed" : (item.filteredOut ? "Filtered out" : "Done"))
                                    Text(item.id.lastPathComponent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(item.id.path)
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
                                            Text(presetID)
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(LuttyTheme.accent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(LuttyTheme.accent.opacity(0.14)))
                                        }
                                    }
                                    .padding(.leading, 20)
                                }
                                if let error = item.error {
                                    Text(error)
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
                note(automation.libraryLoadError ?? automation.message
                     ?? "Could not read the workflow library. Changes cannot be saved.")
            }
            if automation.saved.isEmpty {
                note("No saved workflows yet. Record edits on one file, save them, then run them on other files "
                     + "or use them in Batch.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(automation.saved) { savedRow($0) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Saved workflows")
                .accessibilityIdentifier("lutty.workflows.list")
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "New", systemImage: "plus", detail: "Start a new, empty workflow.",
                                showsTitle: true) { automation.select(nil) }
                    .disabled(libraryLocked)
                Menu {
                    ForEach(WorkflowGraph.starterTemplates()) { template in
                        Button(template.name) {
                            automation.createFromTemplate(template)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                        Text("Template")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: LuttyTheme.actionMinSize)
                    .background { LuttyTheme.optionSurface(selected: false) }
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(libraryLocked)
                .accessibilityLabel("New from Template")
                .optionTooltip("New from Template", detail: "Create a branched workflow from a curated starter template.")
                LuttyIconButton(title: "Import…", systemImage: "square.and.arrow.down",
                                detail: "Add a workflow file to the saved workflows.", showsTitle: true,
                                action: importWorkflow)
                    .disabled(libraryLocked)
            }
            if let reason = busyReason ?? (automation.unsaved
                ? "Save or revert this workflow before opening another or importing." : nil) {
                note(reason)
            }
        }
    }

    private func savedRow(_ workflow: AutomationWorkflow) -> some View {
        let open = automation.draft.id == workflow.id
        let details = savedDetails(workflow)
        return Button {
            if !open { automation.select(workflow.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: Page.automation.icon)
                    .foregroundStyle(open ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workflow.name)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .lineLimit(2)
                    Text(details.joined(separator: " · "))
                        .font(LuttyTheme.secondaryFont)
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
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: open) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        if workflow.hasUnifySteps { parts.append("Unify reel") }
        if workflow.hasCompositeSteps { parts.append("Composite") }
        if automation.batchWorkflowID == workflow.id { parts.append("Chosen in Batch") }
        if automation.draft.id == workflow.id { parts.append(automation.unsaved ? "Open, edited" : "Open") }
        return parts
    }

    // Record: on the current file, before the existing steps, or on the Unify reel; and Pause.

    private var canRecordFile: Bool { workspace.selection != nil && automation.canEdit && !automation.running }

    @ViewBuilder private var recording: some View {
        if isRecording {
            HStack(spacing: 8) {
                LuttyIconButton(title: "Pause Recording", systemImage: "pause.fill",
                                prominent: true, showsTitle: true, action: workspace.pauseWorkflowRecording)
                if automation.recordingUnify {
                    LuttyIconButton(title: "Open Unify", systemImage: Page.unify.icon, showsTitle: true) {
                        workspace.page = .unify
                    }
                } else if automation.recordingComposite {
                    LuttyIconButton(title: "Open Composite", systemImage: Page.record.icon, showsTitle: true) {
                        workspace.page = .record
                        workspace.record.section = .composite
                    }
                }
            }
            note("Recording continues on every tab. Pause it here, with the badge at the bottom of the window or "
                 + "from the Lutty Tools menu.")
        } else {
            let reason = busyReason ?? (workspace.selection == nil
                ? "Show a photo or video in the preview to record edits on it." : nil)
            LuttyIconButton(title: "Record Unify Changes", systemImage: Page.unify.icon,
                            detail: busyReason ?? "Open Unify and record changes to the reel’s media, order, style "
                                + "and options as steps.",
                            showsTitle: true) {
                beginUnifyRecording()
            }
                .disabled(!automation.canEdit || automation.running)
            HStack(spacing: 8) {
                LuttyIconButton(title: "Record", systemImage: "record.circle",
                                detail: reason ?? "Record your edits to the current file as steps, on any tab. New "
                                    + "steps go after the existing ones.",
                                prominent: true, showsTitle: true) { beginRecording() }
                    .disabled(!canRecordFile)
                    .tutorialTarget(.record)
                if !automation.draft.steps.isEmpty {
                    LuttyIconButton(title: "Record at Start", systemImage: "arrow.up.to.line",
                                    detail: reason ?? "Record your edits to the current file as steps before the "
                                        + "existing ones.") { beginRecording(at: 0) }
                        .disabled(!canRecordFile)
                }
            }
            if let reason { note(reason) }
        }
    }

    // Save: Save, with Export, Revert and Remove under Manage.

    @ViewBuilder private var saving: some View {
        HStack(spacing: 8) {
            LuttyIconButton(title: "Save", systemImage: "checkmark", detail: "Save this workflow to the library.",
                            prominent: true, showsTitle: true, action: workspace.saveWorkflow)
                .disabled(!automation.canEdit || !automation.unsaved || automation.draft.actionableCount == 0)
                .tutorialTarget(.saveWorkflow)
            if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            LuttyIconMenu(title: "Manage Workflow", systemImage: "ellipsis.circle",
                          detail: "Export this workflow as a file, revert unsaved changes or remove it.") {
                Button("Export Workflow…", action: exportWorkflow)
                    .disabled(!automation.canEdit || automation.draft.actionableCount == 0)
                Button("Revert Unsaved Changes", action: automation.revert)
                    .disabled(!automation.canEdit || !automation.unsaved)
                Divider()
                Button("Remove Saved Workflow", role: .destructive) { automation.removeSaved(automation.draft.id) }
                    .disabled(savedDraftID == nil || !automation.canEdit || automation.running)
            }
        }
        if let reason = saveReason { note(reason) }
    }

    private var saveReason: String? {
        guard automation.loaded else { return nil }
        if automation.draft.actionableCount == 0 { return "Record at least one step or add a graph node to save this workflow." }
        guard automation.unsaved else { return "No changes to save." }
        if isRecording { return "Pause recording to save." }
        return "This workflow has unsaved changes."
    }

    // Run: Preview and Apply on the current file, the selection or the Unify reel, and Use in Batch.

    @ViewBuilder private var runControls: some View {
        HStack(spacing: 8) {
            runMenu("Preview Workflow", symbol: "eye", purpose: .preview,
                    detail: "Check which files this workflow can run on: the current file, the selected files or the "
                        + "Unify reel. Nothing is changed.")
            runMenu("Apply Workflow", symbol: "checkmark.circle", purpose: .apply,
                    detail: "Apply this workflow’s steps to the current file, the selected files or the Unify reel. "
                        + "Applying to files is one Undo step.")
                .tutorialTarget(.runWorkflow)
        }
        .disabled(!automation.canEdit || automation.running || automation.draft.actionableCount == 0)
        note(runReason ?? runTargets)
        if automation.running {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Running…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
        }
        useInBatch
    }

    private var runReason: String? {
        if automation.draft.actionableCount == 0 { return "Record steps or add graph nodes to run this workflow." }
        if automation.running { return nil }
        return busyReason
    }

    /// What each run target means now, so the menu choices are clear before opening it.
    private var runTargets: String {
        let current = workspace.selection.map { "Current file: \(workspace.mediaTitle($0))." } ?? "No current file."
        let selected = workspace.batchSelection.count
        let hidden = workspace.hiddenSelectionCount
        return current + " Selection: \(selected) \(selected == 1 ? "file" : "files")"
            + (hidden > 0 ? ", \(hidden) hidden by filters." : ".")
            + (automation.draft.hasUnifySteps ? " Unify Reel applies the Unify steps." : "")
    }

    /// A run menu with its title shown, so Preview and Apply read as actions in the inspector.
    private func runMenu(_ title: String, symbol: String, purpose: AutomationRunPurpose, detail: String) -> some View {
        let selected = workspace.batchSelection.count
        // Apply commits, so it carries the accent like the other sections' primary buttons.
        let prominent = purpose == .apply
        return Menu {
            Button("Current File") {
                guard let url = workspace.selection else { return }
                workspace.runAutomation(automation.draft, on: [url], purpose: purpose)
            }
            .disabled(workspace.selection == nil || !runsOnFiles)
            Button("Selection (\(selected) \(selected == 1 ? "File" : "Files"))") {
                let urls = workspace.media.filter(workspace.batchSelection.contains)
                workspace.runAutomation(automation.draft, on: urls, purpose: purpose)
            }
            .disabled(workspace.batchSelection.isEmpty || !runsOnFiles)
            Button("Unify Reel") {
                if purpose == .apply { workspace.page = .unify }
                workspace.runUnifyAutomation(automation.draft, purpose: purpose)
            }
            .disabled(!automation.draft.hasUnifySteps)
            Button("Composite Project") {
                if purpose == .apply {
                    workspace.page = .record
                    workspace.record.section = .composite
                }
                workspace.runCompositeAutomation(automation.draft, purpose: purpose)
            }
            .disabled(!automation.draft.hasCompositeSteps)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title.replacingOccurrences(of: " Workflow", with: ""))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .foregroundStyle(prominent ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background { LuttyTheme.optionSurface(selected: prominent) }
            .contentShape(Rectangle())
        }
        // The button menu style with the plain button style draws the label as given.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail)
    }

    /// The draft has steps or graph nodes that run on files.
    private var runsOnFiles: Bool { automation.draft.runsOnFiles }

    /// Sends the saved workflow to Batch's Apply section, which then shows it as the chosen workflow.
    @ViewBuilder private var useInBatch: some View {
        let reason = batchReason
        let inUse = savedDraftID != nil && automation.batchWorkflowID == savedDraftID
        LuttyIconButton(title: inUse ? "Open in Batch" : "Use in Batch", systemImage: Page.batch.icon,
                        detail: reason ?? "Choose this workflow in Batch, then apply it to the selected files.",
                        showsTitle: true) {
            guard let id = savedDraftID else { return }
            automation.batchWorkflowID = id
            workspace.page = .batch
        }
        .disabled(reason != nil)
        if let reason { note(reason) }
    }

    /// Why the draft cannot be used in Batch, or nil when it can.
    private var batchReason: String? {
        if automation.draft.actionableCount > 0, !automation.draft.runsOnFiles {
            return "Batch applies a workflow’s steps to each file. This workflow only changes the Unify reel or Composite."
        }
        if savedDraftID == nil || automation.unsaved { return "Save this workflow to use it in Batch." }
        if automation.running { return "Wait for the running workflow to finish." }
        return nil
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func beginRecording(at index: Int? = nil) {
        if let selected = workspace.selection { workspace.beginWorkflowRecording(on: selected, at: index) }
    }

    private func beginUnifyRecording(at index: Int? = nil) {
        automation.beginUnify(at: index)
        if automation.recordingUnify { workspace.page = .unify }
    }

    private func beginCompositeRecording(at index: Int? = nil) {
        automation.beginComposite(at: index)
        if automation.recordingComposite {
            workspace.page = .record
            workspace.record.section = .composite
        }
    }

    private func importWorkflow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { automation.importWorkflow(from: url) }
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
                                    .foregroundStyle(item.error != nil ? Color.yellow : (item.filteredOut ? Color.orange : LuttyTheme.secondary))
                                    .accessibilityLabel(item.error != nil ? "Failed" : (item.filteredOut ? "Filtered out" : "Done"))
                                Text(item.id.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                if let error = item.error {
                                    Text(error).foregroundStyle(LuttyTheme.secondary).fixedSize(horizontal: false, vertical: true)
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

/// The in-window recording indicator. It shows on every tab while recording and pauses it.
struct AutomationRecordingBadge: View {
    @ObservedObject var automation: AutomationWorkspace
    @Environment(\.guidedTutorials) private var tutorials

    var body: some View {
        if let detail {
            LuttyIconButton(title: "Pause Recording", systemImage: "pause.circle.fill", detail: detail,
                            prominent: true, action: pause)
                .tutorialTarget(.pause)
        }
    }

    private var detail: String? {
        if let asset = automation.recordingAsset {
            return "Recording edits to \(asset.lastPathComponent). Click to pause."
        }
        if automation.recordingUnify { return "Recording Unify changes. Click to pause." }
        return automation.recordingComposite ? "Recording Composite changes. Click to pause." : nil
    }

    /// Pauses as `Workspace.pauseWorkflowRecording()` does. The badge has only the automation workspace, so it
    /// reports the pause to the tutorial itself.
    private func pause() {
        automation.pause()
        tutorials?.perform(.pause)
    }
}

/// The menu bar's app-wide record command (Lutty Tools). It records on the current file, or on the Unify reel when
/// Unify is open, and pauses a recording in progress, without visiting the Workflows page.
struct WorkflowRecordingCommands: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        Button(workspace.workflowRecordingCommand.menuTitle, action: workspace.performWorkflowRecordingCommand)
            .disabled(!workspace.loadedExamples || workspace.workflowRecordingUnavailableReason != nil)
    }
}

enum AutomationRunPurpose: Equatable, Sendable {
    case preview, apply
}
