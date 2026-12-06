import Foundation
import LuttyCore
import SwiftUI

/// Right-hand inspector for the currently selected node in Workflows › Graph (`workflows.nodeInspector`).
struct WorkflowNodeInspectorView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace

    @StateObject private var sampleState = SampleContextState()

    @MainActor private final class SampleContextState: ObservableObject {
        @Published var context: WorkflowMediaContext?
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
                Divider()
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
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if node.isInput {
                    Text(node.displayTitle)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(
                        "Node Title",
                        text: Binding(
                            get: { node.title ?? node.displayTitle },
                            set: { automation.updateGraphNodeTitle(node.id, title: $0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(LuttyTheme.bodyFont.weight(.medium))
                    .disabled(!editable)
                }
                Label(preflight.displayTitle, systemImage: preflight.symbolName)
                    .labelStyle(.iconOnly)
                    .font(.system(size: 13))
                    .foregroundStyle(preflightColor(preflight))
                    .help(preflight.displayTitle)
            }

            if !node.isInput {
                HStack(spacing: 6) {
                    Toggle(
                        node.enabled ? "Active" : "Bypassed",
                        isOn: Binding(
                            get: { node.enabled },
                            set: { _ in automation.toggleGraphNodeEnabled(node.id) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(LuttyTheme.secondaryFont)
                    .disabled(!editable)
                    .help("Bypass skips this node non-destructively (B).")

                    Spacer(minLength: 0)

                    LuttyIconButton(
                        title: "Duplicate Node",
                        systemImage: "plus.square.on.square",
                        detail: "Duplicate this node (⌘D)."
                    ) {
                        automation.duplicateGraphNode(node.id)
                    }
                    .disabled(!editable)

                    LuttyIconButton(
                        title: "Delete Node",
                        systemImage: "trash",
                        detail: "Remove this node and heal upstream to downstream connections (⌫).",
                        role: .destructive
                    ) {
                        automation.deleteGraphNode(node.id, healConnections: true)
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
            Button {
                workspace.selectRoutedWorkflowFiles(paths, label: node.displayTitle)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LuttyTheme.accent)
                    Text("\(count) of \(report.totalItems) \(report.totalItems == 1 ? "file" : "files") reach this node")
                        .font(LuttyTheme.captionFont.weight(.medium))
                    Spacer(minLength: 0)
                    if !paths.isEmpty {
                        Text("Select")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            }
            .buttonStyle(.plain)
            .disabled(paths.isEmpty)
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
                title: "Unify Reel Steps",
                count: automation.draft.unify.count,
                items: automation.draft.unify.map(\.title),
                emptyText: "Applies recorded Unify reel steps."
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
        return VStack(alignment: .leading, spacing: 8) {
            LuttyValueRow("Target Files", value: "\(targets.count)")
            if let ctx = sampleContext {
                LuttyValueRow("Active File", value: ctx.filename)
                LuttyValueRow("Kind", value: ctx.isVideo ? "Video" : (ctx.isRAW ? "RAW Photo" : "Photo"))
                if let size = ctx.metadata?.pixelSize {
                    LuttyValueRow("Dimensions", value: "\(size.width) × \(size.height)")
                }
                if let duration = ctx.metadata?.duration, duration.isFinite, duration > 0 {
                    LuttyValueRow("Duration", value: String(format: "%.1fs", duration))
                }
            } else {
                Text("Select media in the library to inspect live metadata and routing.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LuttyIconButton(
                title: automation.dryRunRunning ? "Previewing…" : "Preview Flow (\(targets.count))",
                systemImage: "play.circle",
                detail: "Run a non-destructive dry run across the active media targets.",
                prominent: true,
                showsTitle: true
            ) {
                workspace.runWorkflowDryRun()
            }
            .disabled(targets.isEmpty || automation.dryRunRunning)
        }
    }

    private func stepConfigView(node: WorkflowNode, step: AutomationStep) -> some View {
        let styleTitles = Dictionary(
            uniqueKeysWithValues: (workspace.stockStyles + workspace.looks).compactMap { cube in
                workspace.styleToken(cube).map { ($0, cube.title) }
            }
        )
        let summary = node.parameterSummary(availableStyleTitles: styleTitles)
        return VStack(alignment: .leading, spacing: 8) {
            LuttyFormRow("Step Name", field: true) {
                TextField(
                    "Step Name",
                    text: Binding(
                        get: { step.title },
                        set: { automation.updateGraphNodeStepTitle(node.id, title: $0) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(LuttyTheme.secondaryFont)
                .disabled(!editable)
            }
            Text(summary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if step.requiresVideo {
                Label("Requires video — stills will fail unless routed around this node.", systemImage: "film")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if step.usesClickSmartMasks {
                Label("Click mask is specific to source framing; review prompts on target media.", systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if step.usesPointFocusDepth {
                Label("Depth focus point is specific to source framing; consider Auto Foreground.", systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
                editable: editable
            )
            Divider()
            LuttyValueRow("✓ True Branch", value: trueTarget ?? "Unconnected")
            LuttyValueRow("✕ False Branch", value: falseTarget ?? "Unconnected")
        }
    }

    private func switchRouteConfigView(node: WorkflowNode, cases: [WorkflowRouteCase]) -> some View {
        let matchedIndex: Int? = sampleContext.flatMap { ctx in
            cases.firstIndex { $0.condition.evaluate(against: ctx).matched }
        }
        return VStack(alignment: .leading, spacing: 8) {
            if let ctx = sampleContext {
                let matchedText = matchedIndex.map { "Matches Case \($0 + 1): \(cases[$0].label)" } ?? "Routes to Else"
                Text("\(ctx.filename): \(matchedText)")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
            }

            ForEach(Array(cases.enumerated()), id: \.element.id) { idx, routeCase in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text("\(idx + 1).")
                            .font(LuttyTheme.captionFont.monospacedDigit().weight(.semibold))
                            .foregroundStyle(matchedIndex == idx ? LuttyTheme.accent : LuttyTheme.secondary)
                        TextField(
                            "Case Label",
                            text: Binding(
                                get: { routeCase.label },
                                set: { label in
                                    var updated = cases
                                    guard updated.indices.contains(idx) else { return }
                                    updated[idx].label = label
                                    automation.updateGraphNodeSwitchCases(node.id, cases: updated)
                                }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(LuttyTheme.secondaryFont)
                        .disabled(!editable)

                        Button {
                            guard idx > 0 else { return }
                            var updated = cases
                            updated.swapAt(idx, idx - 1)
                            automation.updateGraphNodeSwitchCases(node.id, cases: updated)
                        } label: {
                            Image(systemName: "arrow.up").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable || idx == 0)

                        Button {
                            guard idx + 1 < cases.count else { return }
                            var updated = cases
                            updated.swapAt(idx, idx + 1)
                            automation.updateGraphNodeSwitchCases(node.id, cases: updated)
                        } label: {
                            Image(systemName: "arrow.down").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable || idx + 1 >= cases.count)

                        Button {
                            guard cases.count > 1 else { return }
                            var updated = cases
                            updated.remove(at: idx)
                            automation.updateGraphNodeSwitchCases(node.id, cases: updated)
                        } label: {
                            Image(systemName: "trash").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable || cases.count <= 1)
                    }

                    WorkflowConditionBuilder(
                        condition: Binding(
                            get: { routeCase.condition },
                            set: { newCondition in
                                var updated = cases
                                guard updated.indices.contains(idx) else { return }
                                updated[idx].condition = newCondition
                                automation.updateGraphNodeSwitchCases(node.id, cases: updated)
                            }
                        ),
                        sampleContext: sampleContext,
                        editable: editable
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
                    var updated = cases
                    updated.append(WorkflowRouteCase(
                        label: "Case \(updated.count + 1)",
                        condition: .predicate(.mediaKind(.equals, .photo))
                    ))
                    automation.updateGraphNodeSwitchCases(node.id, cases: updated)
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
                editable: editable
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
        let knownTargets = ExportTarget.allCases.filter { $0 != .custom }
        let isKnownPreset = knownTargets.contains { $0.rawValue == target.presetID }
        let presetChoices: [LuttyChoice<String>] = knownTargets.map { .init($0.rawValue, $0.title) }
            + [.init("__custom__", "Custom Preset ID…")]

        return VStack(alignment: .leading, spacing: 8) {
            LuttyPicker(
                "Preset",
                selection: Binding(
                    get: { isKnownPreset ? target.presetID : "__custom__" },
                    set: { choice in
                        var updated = target
                        if choice != "__custom__" {
                            updated.presetID = choice
                            automation.updateGraphNodeExportTarget(node.id, target: updated)
                        }
                    }
                ),
                choices: presetChoices
            )
            .disabled(!editable)

            LuttyFormRow("Preset ID", field: true) {
                TextField(
                    "instagram-reel",
                    text: Binding(
                        get: { target.presetID },
                        set: { next in
                            let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            var updated = target
                            updated.presetID = trimmed
                            automation.updateGraphNodeExportTarget(node.id, target: updated)
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(LuttyTheme.secondaryFont)
                .disabled(!editable)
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
                        case nil: 0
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
                choices: [
                    .init(0, "Default"),
                    .init(1, "Include GPS"),
                    .init(2, "Strip GPS"),
                ]
            )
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
        case .onDevice: .green
        case .requiresVideo: LuttyTheme.accent
        case .warning: .orange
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
                                .font(.system(size: 12))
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
                                .font(.system(size: 10, weight: .semibold))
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

                if let selection = workspace.selection {
                    LuttyIconButton(
                        title: "Record New Step…",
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
        }
    }

    private func groupHeading(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func paletteButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12))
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
