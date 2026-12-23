import Foundation
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyWorkflow

/// Right-hand inspector for the currently selected node in Workflows › Graph (`workflows.nodeInspector`).
struct WorkflowNodeInspectorView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace

    @StateObject private var sampleState = SampleContextState()
    @FocusState private var customPresetFocused: Bool

    @MainActor private final class SampleContextState: ObservableObject {
        @Published var context: WorkflowMediaContext?
        @Published var editingCustomPreset = false
    }

    private var sampleContext: WorkflowMediaContext? { sampleState.context }

    private var graph: WorkflowGraph { automation.draft.effectiveGraph }

    private var selectedNode: WorkflowNode? {
        guard let id = automation.selectedNodeID else { return nil }
        return graph.node(id: id)
    }

    private var editable: Bool { automation.canEdit && !automation.running }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let node = selectedNode {
                nodeHeader(node)
                nodeRoutedSummary(node)
                LuttyDivider()
                nodeConfiguration(node)
            } else {
                emptySelectionView
            }
        }
        .task(id: sampleTaskKey) {
            guard let url = workspace.selection else {
                sampleState.context = nil
                return
            }
            sampleState.context = await workspace.activeMediaContextSnapshot(for: url)
        }
        .onChange(of: automation.selectedNodeID) { _, _ in
            sampleState.editingCustomPreset = false
        }
    }

    private var sampleTaskKey: String {
        "\(workspace.selection?.path ?? "none")|\(automation.selectedNodeID?.uuidString ?? "none")|\(workspace.mediaInfoRevision)"
    }

    private var emptySelectionView: some View {
        let nonInputCount = graph.nodes.count(where: { !$0.isInput })
        let branchCount = graph.nodes.count(where: { node in
            switch node.kind {
            case .ifElse, .switchRoute, .filter: true
            default: false
            }
        })
        return VStack(alignment: .leading, spacing: 8) {
            Text("Click any node on the graph canvas to edit its settings, conditions, or export routing.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LuttyValueRow("Nodes", value: "\(nonInputCount)")
            LuttyValueRow("Connections", value: "\(graph.edges.count)")
            LuttyValueRow("Branch Nodes", value: "\(branchCount)")
        }
    }

    private func nodeHeader(_ node: WorkflowNode) -> some View {
        let preflight = node.preflightStatus
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Text(node.inspectorMastheadTitle)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if preflight != .bypassed {
                    Text(preflight.displayTitle)
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(preflightColor(preflight))
                        .lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                if node.isInput {
                    Text(node.displayTitle)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    CommitTextField(
                        node.displayTitle,
                        value: node.title ?? "",
                        disabled: !editable,
                        font: LuttyTheme.bodyFont.weight(.medium)
                    ) { automation.updateGraphNodeTitle(node.id, title: $0) }
                    .id("nodeTitle-\(node.id)")
                }
            }

            if !node.isInput {
                HStack(spacing: 6) {
                    Toggle(
                        "Skip",
                        isOn: Binding(
                            get: { !node.enabled },
                            set: { _ in automation.toggleGraphNodeEnabled(node.id) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(LuttyTheme.secondaryFont)
                    .disabled(!editable)
                    .optionTooltip("Skip", detail: "Leaves this step out of runs without deleting it.", key: .fixed(.workflowSkip))
                    .accessibilityLabel("Skip \(node.displayTitle)")
                    .accessibilityValue(node.enabled ? "Active" : "Skipped")

                    Spacer(minLength: 0)

                    LuttyIconMenu(
                        title: "Node Actions",
                        systemImage: "ellipsis",
                        detail: "Duplicate or delete this node."
                    ) {
                        Button {
                            automation.duplicateGraphNode(node.id)
                        } label: {
                            Label("Duplicate (⌘D)", systemImage: "plus.square.on.square")
                        }
                        Divider()
                        Button(role: .destructive) {
                            automation.deleteGraphNode(node.id, healConnections: true)
                        } label: {
                            Label("Delete and Reconnect (⌫)", systemImage: "trash")
                        }
                    }
                    .disabled(!editable)
                }
            }
        }
    }

    @ViewBuilder
    private func nodeRoutedSummary(_ node: WorkflowNode) -> some View {
        if let report = automation.dryRunReport, automation.dryRunWorkflowID == automation.draft.id {
            let count = report.nodeCounts[node.id] ?? 0
            let paths = report.itemTraces
                .filter { $0.visitedNodeIDs.contains(node.id) }
                .map(\.file)
            let branchLine = graph.branchDryRunSummary(for: node, in: report)
            let stale = automation.dryRunStale
            HStack(spacing: 6) {
                Text(branchLine ?? "\(count) of \(report.totalItems) \(report.totalItems == 1 ? "file" : "files") reach this node")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !paths.isEmpty {
                    Button(stale ? "Stale · Select" : "Select") {
                        workspace.selectRoutedWorkflowFiles(paths, branchLabel: "Reached", nodeTitle: node.displayTitle)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .foregroundStyle(stale ? LuttyTheme.warning : LuttyTheme.accent)
                }
            }
            .opacity(stale ? 0.75 : 1.0)
        }
    }

    @ViewBuilder
    private func nodeConfiguration(_ node: WorkflowNode) -> some View {
        switch node.kind {
        case .input:
            inputConfigView

        case .step(let step):
            stepConfigView(node: node, step: step)

        case .ifElse(let condition):
            ifElseConfigView(node: node, condition: condition)

        case .switchRoute(let cases):
            switchRouteConfigView(node: node, cases: cases)

        case .filter(let condition):
            filterConfigView(node: node, condition: condition)

        case .merge:
            mergeConfigView(node: node)

        case .exportPreset(let target):
            exportConfigView(node: node, target: target)

        case .audioMatch:
            setStepSummaryView(
                title: "Match Audio Steps",
                count: automation.draft.audioMatch.count,
                items: automation.draft.audioMatch.map { "\($0.title) · \($0.mode.title)" },
                emptyText: "Replays recorded set-level Match Audio steps on videos routed through this node."
            )

        case .unify:
            setStepSummaryView(
                title: "Reel Steps",
                count: automation.draft.unify.count,
                items: automation.draft.unify.map(\.title),
                emptyText: "Applies recorded Reel steps."
            )

        case .composite:
            setStepSummaryView(
                title: "Composite Steps",
                count: automation.draft.composite.count,
                items: automation.draft.composite.map(\.title),
                emptyText: "Applies recorded Composite scene steps."
            )
        }
    }

    private var inputConfigView: some View {
        let targets = workspace.workflowDryRunTargets
        let filesUnit = targets.count == 1 ? "file" : "files"
        return VStack(alignment: .leading, spacing: 8) {
            LuttyValueRow("Scope", value: workspace.workflowScopeLabel(automation.runScope))
            LuttyValueRow("Target Files", value: "\(targets.count)")
            if let ctx = sampleContext {
                LuttyValueRow("Active File", value: ctx.filename)
                LuttyValueRow("Kind", value: ctx.isVideo ? "Video" : (ctx.isRAW ? "RAW Photo" : "Photo"))
                if let size = ctx.metadata?.pixelSize {
                    LuttyValueRow("Dimensions", value: "\(size.width) × \(size.height)")
                }
                if let duration = ctx.metadata?.duration, duration.isFinite, duration > 0 {
                    LuttyValueRow("Duration", value: String(format: "%.1f s", duration))
                }
            } else {
                Text("Select media in the library to inspect live metadata and routing.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LuttyIconButton(
                title: automation.dryRunRunning ? "Previewing…" : "Preview Flow (\(targets.count) \(filesUnit))",
                systemImage: "play.circle",
                detail: "Run a non-destructive dry run across \(workspace.workflowScopeLabel(automation.runScope)).",
                prominent: true,
                showsTitle: true
            ) {
                workspace.runWorkflowDryRun()
            }
            .disabled(targets.isEmpty || automation.dryRunRunning)
        }
    }

    private func stepConfigView(node: WorkflowNode, step: AutomationStep) -> some View {
        let summary = node.parameterSummary(availableStyleTitles: workspace.workflowStyleTitles)
        return VStack(alignment: .leading, spacing: 8) {
            LuttyFormRow("Step Name", field: true) {
                CommitTextField(
                    "Step Name",
                    value: step.title,
                    disabled: !editable
                ) { automation.updateGraphNodeStepTitle(node.id, title: $0) }
                .id("stepTitle-\(node.id)")
            }
            Text(summary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let sourceNotes: [(tag: String, detail: String)] = [
                step.requiresVideo ? ("video", "Requires video — stills will fail unless routed around this node.") : nil,
                step.usesClickSmartMasks ? ("click mask", "Click mask is specific to source framing; review prompts on target media.") : nil,
                step.usesObjectSmartMasks ? ("object mask", "Object mask is specific to source framing; review seeds or map to Subject on target media.") : nil,
                step.usesPointFocusDepth ? ("focus point", "Depth focus point is specific to source framing; consider Auto Foreground.") : nil,
            ].compactMap { $0 }
            if !sourceNotes.isEmpty {
                let shortSummary = "Source-specific: " + sourceNotes.map(\.tag).joined(separator: " · ")
                let fullDetail = sourceNotes.map(\.detail).joined(separator: "\n")
                Label(shortSummary, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .optionTooltip("Source-Specific Notes", detail: fullDetail)
            }
            LuttyIconButton(
                title: "Inspect Output Preview",
                systemImage: "eye",
                detail: "Evaluate this node on the active media file and show its mini preview.",
                showsTitle: true
            ) {
                automation.showMiniPreview = true
                workspace.inspectWorkflowNodePreview(nodeID: node.id)
            }
            .disabled(workspace.selection == nil)
        }
    }

    private func ifElseConfigView(node: WorkflowNode, condition: WorkflowCondition) -> some View {
        let trueTarget = connectedTargetTitle(from: node.id, port: .trueBranch)
        let falseTarget = connectedTargetTitle(from: node.id, port: .falseBranch)
        return VStack(alignment: .leading, spacing: 8) {
            WorkflowConditionBuilder(
                condition: Binding(
                    get: { condition },
                    set: { automation.updateGraphNodeCondition(node.id, condition: $0) }
                ),
                sampleContext: sampleContext,
                currentLibraryFilter: workspace.libraryFilter,
                editable: editable,
                trueOutcome: "True (goes to the True branch)",
                falseOutcome: "False (goes to the False branch)",
                scanProgressNotice: automation.dryRunPartialNotice
            )
            LuttyDivider()
            LuttyValueRow("True Branch", value: trueTarget ?? "Unconnected")
            LuttyValueRow("False Branch", value: falseTarget ?? "Unconnected")
        }
    }

    private func switchRouteConfigView(node: WorkflowNode, cases: [WorkflowRouteCase]) -> some View {
        let matchedIndex: Int? = sampleContext.flatMap { ctx in
            cases.firstIndex { $0.condition.evaluate(against: ctx).matched }
        }
        return VStack(alignment: .leading, spacing: 8) {
            if let ctx = sampleContext {
                let matchedText = matchedIndex.map { "goes to '\(cases[$0].portSummary)'" } ?? "goes to Else"
                let firstFacts = matchedIndex.flatMap { cases[$0].condition.observedFactSummaries(for: ctx) } ?? []
                let subject = firstFacts.isEmpty ? ctx.filename : firstFacts.joined(separator: " · ")
                Text("This file: \(subject) → \(matchedText)")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Array(cases.enumerated()), id: \.element.id) { idx, routeCase in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text("\(idx + 1).")
                            .font(LuttyTheme.captionFont.monospacedDigit().weight(.semibold))
                            .foregroundStyle(matchedIndex == idx ? LuttyTheme.accent : LuttyTheme.secondary)
                        CommitTextField(
                            routeCase.condition.sentence,
                            value: routeCase.hasGenericLabel ? "" : routeCase.label,
                            disabled: !editable
                        ) { label in
                            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                            automation.updateSwitchCaseLabel(
                                node.id,
                                caseID: routeCase.id,
                                label: trimmed.isEmpty ? routeCase.condition.sentence : trimmed
                            )
                        }
                        .id("caseLabel-\(routeCase.id)")

                        Button {
                            automation.moveSwitchCase(node.id, caseID: routeCase.id, by: -1)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(LuttyTheme.microFont)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable || idx == 0)
                        .accessibilityLabel("Move Case Up")
                        .optionTooltip("Move Case Up", detail: "Evaluate this branch earlier in the switch order.")

                        Button {
                            automation.moveSwitchCase(node.id, caseID: routeCase.id, by: 1)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(LuttyTheme.microFont)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable || idx + 1 >= cases.count)
                        .accessibilityLabel("Move Case Down")
                        .optionTooltip("Move Case Down", detail: "Evaluate this branch later in the switch order.")

                        Button {
                            automation.deleteSwitchCase(node.id, caseID: routeCase.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(LuttyTheme.microFont)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable || cases.count <= 1)
                        .accessibilityLabel("Delete Case")
                        .optionTooltip("Delete Case", detail: "Remove this branch from the switch node.")
                    }

                    WorkflowConditionBuilder(
                        condition: Binding(
                            get: { routeCase.condition },
                            set: { newCondition in
                                automation.updateSwitchCaseCondition(node.id, caseID: routeCase.id, condition: newCondition)
                            }
                        ),
                        sampleContext: sampleContext,
                        currentLibraryFilter: workspace.libraryFilter,
                        editable: editable,
                        trueOutcome: "True (matches '\(routeCase.portSummary)')",
                        falseOutcome: "False",
                        scanProgressNotice: nil,
                        showsLiveEvaluation: false
                    )
                }
                .padding(8)
                .background { LuttyTheme.optionSurface(selected: matchedIndex == idx, cornerRadius: LuttyTheme.fieldCornerRadius) }
            }

            HStack {
                LuttyIconButton(
                    title: "Add Case",
                    systemImage: "plus",
                    detail: "Add another switch route case.",
                    showsTitle: true
                ) {
                    automation.addSwitchCase(node.id)
                }
                .disabled(!editable || cases.count >= WorkflowGraph.maxSwitchCases)
                Spacer(minLength: 0)
                Text("Else → \(connectedTargetTitle(from: node.id, port: .elseBranch) ?? "Unconnected")")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    private func filterConfigView(node: WorkflowNode, condition: WorkflowCondition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Matching files continue; non-matching files stop cleanly.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            WorkflowConditionBuilder(
                condition: Binding(
                    get: { condition },
                    set: { automation.updateGraphNodeCondition(node.id, condition: $0) }
                ),
                sampleContext: sampleContext,
                currentLibraryFilter: workspace.libraryFilter,
                editable: editable,
                trueOutcome: "True (continues downstream)",
                falseOutcome: "False (stops branch)",
                scanProgressNotice: automation.dryRunPartialNotice
            )
        }
    }

    private func mergeConfigView(node: WorkflowNode) -> some View {
        let incoming = graph.edges.filter { $0.toNode == node.id }
        let outgoing = connectedTargetTitle(from: node.id, port: .out)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Combines converging branches into shared downstream steps.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LuttyValueRow("Incoming Wires", value: "\(incoming.count)")
            ForEach(incoming) { edge in
                let sourceName = graph.node(id: edge.fromNode)?.displayTitle ?? "Node"
                Text("• \(sourceName) (\(edge.fromPort.rawToken))")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            LuttyValueRow("Next Node", value: outgoing ?? "Unconnected")
        }
    }

    private func exportConfigView(node: WorkflowNode, target: WorkflowExportTarget) -> some View {
        let knownTargets = ExportTarget.allCases.filter { !$0.isCustomPreset }
        let isKnownPreset = knownTargets.contains { $0.rawValue == target.presetID }
        let presetChoices: [LuttyChoice<String>] = knownTargets.map { .init($0.rawValue, $0.title) }
            + [.init("__custom__", "Custom Preset ID…")]

        return VStack(alignment: .leading, spacing: 8) {
            LuttyPicker(
                "Preset",
                selection: Binding(
                    get: { (!sampleState.editingCustomPreset && isKnownPreset) ? target.presetID : "__custom__" },
                    set: { choice in
                        if choice == "__custom__" {
                            sampleState.editingCustomPreset = true
                            customPresetFocused = true
                        } else {
                            sampleState.editingCustomPreset = false
                            automation.updateGraphNodeExportTarget(node.id, target: target.choosing(presetID: choice))
                        }
                    }
                ),
                choices: presetChoices
            )
            .disabled(!editable)

            if sampleState.editingCustomPreset || !isKnownPreset {
                LuttyFormRow("Preset ID", field: true) {
                    CommitTextField(
                        "instagram-reel",
                        value: target.presetID,
                        disabled: !editable,
                        externalFocus: $customPresetFocused
                    ) { next in
                        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, trimmed != target.presetID else { return }
                        automation.updateGraphNodeExportTarget(
                            node.id,
                            target: target.choosing(presetID: trimmed),
                            coalesceKey: "exportPreset:\(node.id.uuidString)"
                        )
                    }
                    .id("exportPreset-\(node.id)")
                }
            }

            LuttyPicker(
                "Media Scope",
                selection: Binding(
                    get: { target.kind },
                    set: { next in
                        var updated = target
                        updated.kind = next
                        automation.updateGraphNodeExportTarget(node.id, target: updated)
                    }
                ),
                choices: [
                    .init(.any, "Any Media"),
                    .init(.photo, "Photos Only"),
                    .init(.video, "Videos Only"),
                ]
            )
            .disabled(!editable)

            LuttyPicker(
                "Aspect",
                selection: Binding<String>(
                    get: { target.aspect ?? "" },
                    set: { next in
                        var updated = target
                        updated.aspect = (next == "keep" || next == "set") ? next : nil
                        automation.updateGraphNodeExportTarget(node.id, target: updated)
                    }
                ),
                choices: [
                    .init("", "Default"),
                    .init("keep", "Keep Aspect"),
                    .init("set", "Fit Preset Aspect"),
                ]
            )
            .disabled(!editable)

            LuttyPicker(
                "Location",
                selection: Binding<Int>(
                    get: {
                        switch target.includeLocation {
                        case nil: target.needsLocationChoice ? 2 : 0
                        case true?: 1
                        case false?: 2
                        }
                    },
                    set: { next in
                        var updated = target
                        updated.includeLocation = switch next {
                        case 1: true
                        case 2: false
                        default: nil
                        }
                        automation.updateGraphNodeExportTarget(node.id, target: updated)
                    }
                ),
                choices: (target.needsLocationChoice ? [] : [.init(0, "Default")])
                    + [.init(1, "Include"), .init(2, "Leave Out")]
            )
            .optionTooltip("Location", detail: "Whether files from this node keep the place they were taken.")
            .disabled(!editable)
        }
    }

    private func setStepSummaryView(title: String, count: Int, items: [String], emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyValueRow(title, value: "\(count)")
            if items.isEmpty {
                Text(emptyText)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { _, line in
                    Text("• \(line)")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
        }
    }

    private func connectedTargetTitle(from nodeID: UUID, port: WorkflowPort) -> String? {
        guard let edge = graph.edges.first(where: { $0.fromNode == nodeID && $0.fromPort == port }),
              let target = graph.node(id: edge.toNode) else { return nil }
        return target.displayTitle
    }

    private func preflightColor(_ status: WorkflowNodePreflight) -> Color {
        switch status {
        case .onDevice: LuttyTheme.success
        case .requiresVideo: LuttyTheme.accent
        case .warning: LuttyTheme.warning
        case .bypassed: LuttyTheme.secondary
        }
    }
}

// MARK: - Node Palette (`workflows.nodePalette`)

struct WorkflowNodePaletteView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace

    private var editable: Bool { automation.canEdit && !automation.running }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            groupHeading("Flow Control")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                paletteButton("If / Else", icon: "arrow.triangle.branch") {
                    automation.addGraphNode(.ifElse(.predicate(.orientation(.equals, .portrait))))
                }
                paletteButton("Switch", icon: "point.3.connected.trianglepath.dotted") {
                    automation.addGraphNode(.switchRoute([
                        WorkflowRouteCase(label: "Photo", condition: .predicate(.mediaKind(.equals, .photo))),
                        WorkflowRouteCase(label: "Portrait Video", condition: .all([
                            .predicate(.mediaKind(.equals, .video)),
                            .predicate(.orientation(.equals, .portrait)),
                        ])),
                    ]))
                }
                paletteButton("Filter", icon: "line.3.horizontal.decrease.circle") {
                    automation.addGraphNode(.filter(.not(.predicate(.cullMark(.equals, [.reject])))))
                }
                paletteButton("Merge", icon: "arrow.triangle.merge") {
                    automation.addGraphNode(.merge)
                }
            }

            groupHeading("Quick Steps")
            VStack(alignment: .leading, spacing: 5) {
                ForEach(WorkflowQuickStepPreset.allCases) { preset in
                    Button {
                        if let step = try? preset.makeStep() {
                            automation.addGraphNode(.step(step))
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: preset.symbol)
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.accent)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.title)
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .foregroundStyle(LuttyTheme.primary)
                                Text(preset.subtitle)
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "plus")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!editable)
                }

                let savedRecipes = workspace.workflow.recipes
                LuttyTitleMenu(
                    "+ Apply Saved Recipe",
                    systemImage: "doc.text",
                    fillsWidth: true,
                    detail: savedRecipes.isEmpty
                        ? "Save an Edit Recipe in Styles › Recipes first."
                        : "Embed a portable snapshot of a saved Edit Recipe as a step in this workflow."
                ) {
                    ForEach(savedRecipes) { recipe in
                        Button(recipe.name) {
                            do {
                                let step = try workspace.makeWorkflowStep(from: recipe)
                                automation.addGraphNode(.step(step))
                                workspace.succeeded(doing: "add the step")
                            } catch {
                                workspace.report(error, doing: "add the step", unaffected: "The workflow is unchanged.")
                            }
                        }
                    }
                }
                .disabled(!editable || savedRecipes.isEmpty)
                .accessibilityIdentifier("lutty.workflows.palette.applyRecipe")

                let savedCustomStyles = workspace.customStyles
                LuttyTitleMenu(
                    "+ Apply Custom Style",
                    systemImage: "camera.filters",
                    fillsWidth: true,
                    detail: savedCustomStyles.isEmpty
                        ? "Save a Custom Style in Styles › Style Library first."
                        : "Embed a portable snapshot of a saved Custom Style as a step in this workflow."
                ) {
                    ForEach(savedCustomStyles) { customStyle in
                        Button(customStyle.name) {
                            do {
                                let step = try workspace.makeWorkflowStep(from: customStyle)
                                automation.addGraphNode(.step(step))
                                workspace.succeeded(doing: "add the step")
                            } catch {
                                workspace.report(error, doing: "add the step", unaffected: "The workflow is unchanged.")
                            }
                        }
                    }
                }
                .disabled(!editable || savedCustomStyles.isEmpty)
                .accessibilityIdentifier("lutty.workflows.palette.applyCustomStyle")

                if let selection = workspace.selection {
                    LuttyIconButton(
                        title: "Record Steps…",
                        systemImage: "record.circle",
                        detail: "Record edits on \(selection.lastPathComponent) directly into this workflow.",
                        showsTitle: true
                    ) {
                        workspace.beginWorkflowRecording(on: selection)
                    }
                    .disabled(!editable)
                }
            }

            groupHeading("Output")
            paletteButton("Export Preset", icon: "square.and.arrow.up") {
                automation.addGraphNode(
                    .exportPreset(WorkflowExportTarget(presetID: "youtube-4k", kind: .any)),
                    title: "Export Preset"
                )
            }

            LuttyGroupLabel("Templates")
            LuttyTitleMenu(
                "New from Template…",
                systemImage: "point.3.connected.trianglepath.dotted",
                fillsWidth: true,
                detail: automation.unsaved
                    ? "Save or revert this workflow before creating one from a template."
                    : "Create a branched workflow from a curated starter template."
            ) {
                ForEach(WorkflowGraph.starterTemplates()) { template in
                    Button(template.name) {
                        automation.createFromTemplate(template)
                    }
                }
            }
            .disabled(!editable || automation.unsaved)
        }
        .onAppear {
            workspace.workflow.reloadRecipes()
            workspace.syncCustomStylesFromStore()
        }
    }

    private func groupHeading(_ title: String) -> some View {
        LuttyGroupLabel(title)
    }

    private func paletteButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable)
    }
}
