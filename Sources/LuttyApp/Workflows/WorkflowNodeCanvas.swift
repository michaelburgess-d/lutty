import AppKit
import Foundation
import LuttyCore
import SwiftUI
import LuttyProject
import LuttyWorkflow

/// Interactive visual DAG editor & Batch pipeline inspector (`List | Graph`).
struct WorkflowNodeCanvas: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    @StateObject private var state = CanvasState()

    @MainActor private final class CanvasState: ObservableObject {
        @Published var panOffset = CGSize.zero
        @Published var zoom: CGFloat = 1.0
        @Published var canvasSize = CGSize(width: 720, height: 480)
        var lastFittedWorkflowID: UUID?

        // Pan / pinch gesture state
        var panStartOffset: CGSize?
        var pinchStartZoom: CGFloat?

        // Transient node drag state (does not mutate `automation.draft` until drag ends)
        @Published var draggingNodeID: UUID?
        @Published var draggingPosition: WorkflowPoint?
        var dragStartNodeOrigin: WorkflowPoint?
        @Published var activeGuides: [WorkflowAlignmentGuide] = []
        @Published var hoveredInsertEdgeID: UUID?

        // Wire creation drag state
        @Published var activeWireFrom: (nodeID: UUID, port: WorkflowPort)?
        @Published var activeWireCursorScreen: CGPoint?
        @Published var hoveredTargetNodeID: UUID?
        @Published var showMiniMap = true

        // Live focused-file route trace (`UX-242` item 4)
        @Published var focusedFileTrace: WorkflowItemTrace?
        @Published var focusedFileTraceKey: String = ""

        // Scroll zoom & middle-mouse pan monitor state
        var isCanvasHovered = false
        var isMiddleMousePanning = false
        var middleMouseStartLocation: CGPoint?
        var middleMouseStartOffset: CGSize?
        nonisolated(unsafe) private var eventMonitor: Any?

        func resetTransientDrag() {
            draggingNodeID = nil
            draggingPosition = nil
            dragStartNodeOrigin = nil
            activeGuides = []
            hoveredInsertEdgeID = nil
            activeWireFrom = nil
            activeWireCursorScreen = nil
            hoveredTargetNodeID = nil
        }

        func installEventMonitor(
            onZoom: @escaping @MainActor (CGFloat) -> Void,
            onPanDelta: @escaping @MainActor (CGFloat, CGFloat) -> Void
        ) {
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .otherMouseDown, .otherMouseDragged, .otherMouseUp]
            ) { [weak self] event in
                guard let self else { return event }
                return self.handleMonitorEvent(event, onZoom: onZoom, onPanDelta: onPanDelta)
            }
        }

        private func handleMonitorEvent(
            _ event: NSEvent,
            onZoom: (CGFloat) -> Void,
            onPanDelta: (CGFloat, CGFloat) -> Void
        ) -> NSEvent? {
            guard event.window?.isKeyWindow == true, !CameraDesk.coversWindow else { return event }
            switch event.type {
            case .scrollWheel:
                guard isCanvasHovered else { return event }
                if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
                    let scaleStep: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.04
                    let factor = exp(event.scrollingDeltaY * scaleStep)
                    guard factor.isFinite, factor > 0 else { return nil }
                    onZoom(zoom * factor)
                } else {
                    onPanDelta(event.scrollingDeltaX, event.scrollingDeltaY)
                }
                return nil
            case .otherMouseDown:
                guard event.buttonNumber == 2, isCanvasHovered else { return event }
                isMiddleMousePanning = true
                middleMouseStartLocation = event.locationInWindow
                middleMouseStartOffset = panOffset
                return nil
            case .otherMouseDragged:
                guard isMiddleMousePanning,
                      let startLoc = middleMouseStartLocation,
                      let startOffset = middleMouseStartOffset else { return event }
                let dx = event.locationInWindow.x - startLoc.x
                let dy = event.locationInWindow.y - startLoc.y
                panOffset = CGSize(
                    width: startOffset.width + dx,
                    height: startOffset.height - dy
                )
                return nil
            case .otherMouseUp:
                guard isMiddleMousePanning else { return event }
                isMiddleMousePanning = false
                middleMouseStartLocation = nil
                middleMouseStartOffset = nil
                return nil
            default:
                return event
            }
        }

        func removeEventMonitor() {
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
                eventMonitor = nil
            }
            isCanvasHovered = false
            isMiddleMousePanning = false
            middleMouseStartLocation = nil
            middleMouseStartOffset = nil
        }

        deinit {
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    private static let minZoom: CGFloat = 0.35
    private static let maxZoom: CGFloat = 2.0
    fileprivate static let canvasSpace = "luttyWorkflowCanvas"

    private var isEditable: Bool { automation.canEdit && !automation.running }

    private var displayedWorkflow: AutomationWorkflow? {
        automation.draft
    }

    private var graph: WorkflowGraph {
        displayedWorkflow?.effectiveGraph ?? WorkflowGraph.fromLinear(steps: [])
    }

    private var renderGraph: WorkflowGraph {
        var current = graph
        if let draggingID = state.draggingNodeID,
           let draggingPos = state.draggingPosition,
           let index = current.nodes.firstIndex(where: { $0.id == draggingID }) {
            current.nodes[index].position = draggingPos
        }
        return current
    }

    private var selectedNodeID: UUID? {
        automation.selectedNodeID
    }

    private func setSelectedNodeID(_ id: UUID?) {
        automation.selectedNodeID = id
    }

    private var matchingDryRunReport: WorkflowDryRunReport? {
        guard let workflow = displayedWorkflow,
              automation.dryRunWorkflowID == workflow.id else { return nil }
        return automation.dryRunReport
    }

    private var isDryRunStale: Bool {
        matchingDryRunReport != nil && automation.dryRunStale
    }

    private var activeSelectionTrace: WorkflowItemTrace? {
        guard let selection = workspace.selection else { return nil }
        if let report = matchingDryRunReport, !automation.dryRunStale {
            let key = LibraryPathKey.normalizedFilePath(selection.path)
            if let found = report.itemTraces.first(where: { LibraryPathKey.normalizedFilePath($0.file) == key }) {
                return found
            }
        }
        return state.focusedFileTraceKey == focusedTraceKey ? state.focusedFileTrace : nil
    }

    private var focusedTraceKey: String {
        let sel = workspace.selection?.path ?? "none"
        let wfID = displayedWorkflow?.id.uuidString ?? "none"
        let nodeCount = graph.nodes.count
        let edgeCount = graph.edges.count
        let enabledSig = graph.nodes.map { $0.enabled ? "1" : "0" }.joined()
        return "\(sel)|\(wfID)|\(nodeCount)|\(edgeCount)|\(enabledSig)|\(workspace.mediaInfoRevision)|\(automation.graphUndo.undoCount)"
    }

    private var styleTitles: [String: String] {
        workspace.workflowStyleTitles
    }

    var body: some View {
        VStack(spacing: 0) {
            topStripBar
            if let error = automation.graphError {
                errorBanner(error)
            }
            canvasBody
        }
        .background(LuttyTheme.canvas)
        .task(id: focusedTraceKey) {
            let key = focusedTraceKey
            guard let selection = workspace.selection,
                  let wf = displayedWorkflow else {
                state.focusedFileTrace = nil
                state.focusedFileTraceKey = key
                return
            }
            let trace = await workspace.evaluateFocusedFileTrace(for: wf, source: selection)
            guard !Task.isCancelled else { return }
            state.focusedFileTrace = trace
            state.focusedFileTraceKey = key
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.workflows.graphCanvas")
    }

    // MARK: - Unified Flat Preview Top Strip (`UX-240`, `UX-242`)

    private var topStripBar: some View {
        let targetCount = workspace.workflowDryRunTargets.count
        return ViewThatFits(in: .horizontal) {
            topStripBarContent(targetCount: targetCount, showScope: true, compactPreview: false)
            topStripBarContent(targetCount: targetCount, showScope: false, compactPreview: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.workflows.graphModeBar")
    }

    private func topStripBarContent(
        targetCount: Int,
        showScope: Bool,
        compactPreview: Bool
    ) -> some View {
        PreviewTopStripBar {
            WorkflowAddNodeMenu(
                workspace: workspace,
                automation: automation,
                isEditable: isEditable
            )

            if let selectedEdgeID = automation.selectedEdgeID {
                PreviewTopStripButton(
                    systemImage: "scissors",
                    isDestructive: true,
                    accessibilityLabel: "Disconnect Wire"
                ) {
                    automation.disconnectGraphEdge(selectedEdgeID)
                }
                .fixedSize()
                .disabled(!isEditable)
                .opacity(isEditable ? 1 : LuttyTheme.disabledOpacity)
                .optionTooltip("Disconnect Wire", detail: "Removes the selected wire. The nodes stay. ⌫ does the same.")
            }

            if showScope {
                PreviewTopStripDivider()
                scopeStatusLabel
            }
        } trailing: {
            previewFlowButton(targetCount: targetCount, compact: compactPreview)

            WorkflowCanvasViewMenu(
                automation: automation,
                zoom: state.zoom,
                isEditable: isEditable,
                showMiniMap: $state.showMiniMap,
                onFitGraph: { fitGraph() },
                onSetZoom: { setZoom($0) }
            )

            PreviewTopStripDivider()

            viewModeToggle
        }
    }

    private var scopeStatusLabel: some View {
        let scopeTitle = workspace.workflowScopeLabel(automation.runScope)
        return Text("Scope: \(scopeTitle) · change in header")
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .optionTooltip("Run Scope", detail: "Which files this workflow runs on. Change it at the top of the Workflows tab.")
    }

    private func previewFlowButton(targetCount: Int, compact: Bool = false) -> some View {
        let filesUnit = targetCount == 1 ? "file" : "files"
        let disabled = targetCount == 0 || automation.dryRunRunning || displayedWorkflow == nil
        let title: String? = if compact {
            nil
        } else if isDryRunStale {
            "Preview again"
        } else {
            "Preview (\(targetCount))"
        }
        let icon: String = if automation.dryRunRunning {
            "hourglass"
        } else if isDryRunStale {
            "arrow.clockwise"
        } else {
            "play.circle"
        }
        return PreviewTopStripButton(
            title,
            systemImage: icon,
            isSelected: isDryRunStale || (matchingDryRunReport != nil && !isDryRunStale),
            tint: isDryRunStale ? LuttyTheme.warning : nil,
            accessibilityLabel: isDryRunStale
                ? "Preview again"
                : "Preview Flow (\(targetCount) \(filesUnit))"
        ) {
            workspace.runWorkflowDryRun()
        }
        .fixedSize()
        .disabled(disabled)
        .opacity(disabled ? LuttyTheme.disabledOpacity : 1)
        .optionTooltip(
            isDryRunStale ? "Preview Again" : "Preview Flow",
            detail: isDryRunStale
                ? "The counts are out of date. Works out again where \(targetCount) \(filesUnit) would go."
                : "Shows where \(targetCount) \(filesUnit) would go. No file changes."
        )
        .accessibilityIdentifier(isDryRunStale ? "lutty.workflows.previewAgain" : "lutty.workflows.previewFlow")
    }

    private var viewModeToggle: some View {
        let activeMode: WorkflowViewMode = automation.viewMode
        return HStack(spacing: 2) {
            PreviewTopStripButton(
                "List",
                isSelected: activeMode == .list,
                accessibilityLabel: "Return to List view"
            ) {
                automation.viewMode = .list
            }
            .fixedSize()
            .accessibilityIdentifier("lutty.workflows.exitGraphMode")
            .optionTooltip("List", detail: "Shows the steps as a list in the inspector. Esc does the same.")

            PreviewTopStripButton(
                "Graph",
                isSelected: activeMode == .graph,
                accessibilityLabel: "Graph view"
            ) {
                automation.viewMode = .graph
            }
            .fixedSize()
            .accessibilityIdentifier("lutty.workflows.graphModeButton")
            .optionTooltip("Graph", detail: "Shows the steps as connected nodes on the stage.")
        }
        .fixedSize()
        .layoutPriority(2)
    }

    private func errorBanner(_ error: String) -> some View {
        LuttyBanner(
            severity: .warning,
            message: error,
            dismissal: .dismiss { automation.clearGraphError() }
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Canvas Body

    private var canvasBody: some View {
        let currentGraph = renderGraph
        let nodesByID = Dictionary(currentGraph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                dotGridLayer(size: geometry.size)
                alignmentGuidesLayer(size: geometry.size)
                wiresLayer(size: geometry.size, currentGraph: currentGraph, nodesByID: nodesByID)
                wireBadgesLayer(currentGraph: currentGraph, nodesByID: nodesByID)
                nodesLayer(currentGraph: currentGraph)
                dropInsertPillLayer(currentGraph: currentGraph, nodesByID: nodesByID)
                overlaysLayer(size: geometry.size, currentGraph: currentGraph, nodesByID: nodesByID)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .coordinateSpace(name: Self.canvasSpace)
            .contentShape(Rectangle())
            .onHover { hovering in
                state.isCanvasHovered = hovering
            }
            .onTapGesture(coordinateSpace: .named(Self.canvasSpace)) { location in
                let worldPoint = screenToCanvas(location)
                let hitThreshold = max(14.0, 14.0 / Double(state.zoom))
                if isEditable,
                   let hit = WorkflowCanvasGeometry.nearestEdge(
                       to: worldPoint,
                       in: currentGraph,
                       threshold: hitThreshold
                   ) {
                    automation.selectedEdgeID = hit.edge.id
                } else {
                    setSelectedNodeID(nil)
                    automation.selectedEdgeID = nil
                }
            }
            .gesture(backgroundPanGesture)
            .simultaneousGesture(magnificationGesture)
            .onAppear {
                state.canvasSize = geometry.size
                fitIfWorkflowChanged(size: geometry.size)
                state.installEventMonitor(
                    onZoom: { nextZoom in setZoom(nextZoom) },
                    onPanDelta: { dx, dy in
                        state.panOffset = CGSize(
                            width: state.panOffset.width + dx,
                            height: state.panOffset.height + dy
                        )
                    }
                )
            }
            .onDisappear {
                state.resetTransientDrag()
                state.removeEventMonitor()
            }
            .onChange(of: isEditable) { _, editable in
                if !editable {
                    state.resetTransientDrag()
                }
            }
            .onChange(of: geometry.size) { _, newSize in
                state.canvasSize = newSize
                if state.lastFittedWorkflowID != displayedWorkflow?.id {
                    fitIfWorkflowChanged(size: newSize)
                }
            }
            .onChange(of: displayedWorkflow?.id) { _, _ in
                state.resetTransientDrag()
                fitIfWorkflowChanged(size: geometry.size)
            }
        }
    }

    // MARK: - Coordinate Math

    private func canvasToScreen(_ pt: WorkflowPoint) -> CGPoint {
        CGPoint(
            x: CGFloat(pt.x) * state.zoom + state.panOffset.width,
            y: CGFloat(pt.y) * state.zoom + state.panOffset.height
        )
    }

    private func screenToCanvas(_ pt: CGPoint) -> WorkflowPoint {
        WorkflowPoint(
            x: Double((pt.x - state.panOffset.width) / state.zoom),
            y: Double((pt.y - state.panOffset.height) / state.zoom)
        )
    }

    private func setZoom(_ next: CGFloat) {
        let clamped = min(Self.maxZoom, max(Self.minZoom, next))
        let center = CGPoint(x: state.canvasSize.width / 2, y: state.canvasSize.height / 2)
        let worldCenter = screenToCanvas(center)
        state.zoom = clamped
        state.panOffset = CGSize(
            width: center.x - CGFloat(worldCenter.x) * clamped,
            height: center.y - CGFloat(worldCenter.y) * clamped
        )
        persistViewportIfNeeded()
    }

    private func fitGraph(size: CGSize? = nil) {
        let targetSize = size ?? state.canvasSize
        guard targetSize.width > 10, targetSize.height > 10 else { return }
        let fit = WorkflowCanvasViewport.fitTransform(
            graph: graph,
            viewportWidth: Double(targetSize.width),
            viewportHeight: Double(targetSize.height),
            padding: 56,
            minZoom: Double(Self.minZoom),
            maxZoom: 1.25
        )
        state.zoom = CGFloat(fit.zoom)
        state.panOffset = CGSize(width: fit.offset.x, height: fit.offset.y)
        persistViewportIfNeeded()
    }

    private func fitIfWorkflowChanged(size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        let workflowID = displayedWorkflow?.id
        state.lastFittedWorkflowID = workflowID
        if let workflowID, let saved = automation.savedCanvasViewport(for: workflowID) {
            state.panOffset = saved.panOffset
            state.zoom = saved.zoom
        } else {
            fitGraph(size: size)
        }
    }

    private func persistViewportIfNeeded() {
        guard let workflowID = displayedWorkflow?.id else { return }
        automation.saveCanvasViewport(for: workflowID, panOffset: state.panOffset, zoom: state.zoom)
    }

    // MARK: - Gestures

    private var backgroundPanGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.canvasSpace))
            .onChanged { value in
                guard state.draggingNodeID == nil, state.activeWireFrom == nil else { return }
                if state.panStartOffset == nil { state.panStartOffset = state.panOffset }
                let base = state.panStartOffset ?? state.panOffset
                state.panOffset = CGSize(
                    width: base.width + value.translation.width,
                    height: base.height + value.translation.height
                )
            }
            .onEnded { _ in
                state.panStartOffset = nil
                persistViewportIfNeeded()
            }
    }

    private var magnificationGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if state.pinchStartZoom == nil { state.pinchStartZoom = state.zoom }
                let base = state.pinchStartZoom ?? state.zoom
                setZoom(base * value.magnification)
            }
            .onEnded { _ in
                state.pinchStartZoom = nil
                persistViewportIfNeeded()
            }
    }

    // MARK: - Background Dot Grid & Alignment Guides

    private func dotGridLayer(size: CGSize) -> some View {
        let currentZoom = state.zoom
        let currentPan = state.panOffset
        return Canvas { ctx, canvasSize in
            let step = max(16.0, 24.0 * currentZoom)
            let offsetX = currentPan.width.truncatingRemainder(dividingBy: step)
            let offsetY = currentPan.height.truncatingRemainder(dividingBy: step)
            let dotColor = Color.white.opacity(0.08)
            var x = offsetX < 0 ? offsetX + step : offsetX
            while x < canvasSize.width {
                var y = offsetY < 0 ? offsetY + step : offsetY
                while y < canvasSize.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(dotColor))
                    y += step
                }
                x += step
            }
        }
        .allowsHitTesting(false)
    }

    private func alignmentGuidesLayer(size: CGSize) -> some View {
        let guides = state.activeGuides
        let currentZoom = state.zoom
        let currentPan = state.panOffset
        return Canvas { ctx, canvasSize in
            guard !guides.isEmpty else { return }
            let style = StrokeStyle(lineWidth: 1, dash: [5, 4])
            for guide in guides {
                var path = Path()
                switch guide.axis {
                case .vertical:
                    let sx = CGFloat(guide.coordinate) * currentZoom + currentPan.width
                    path.move(to: CGPoint(x: sx, y: 0))
                    path.addLine(to: CGPoint(x: sx, y: canvasSize.height))
                case .horizontal:
                    let sy = CGFloat(guide.coordinate) * currentZoom + currentPan.height
                    path.move(to: CGPoint(x: 0, y: sy))
                    path.addLine(to: CGPoint(x: canvasSize.width, y: sy))
                }
                ctx.stroke(path, with: .color(LuttyTheme.accent.opacity(0.7)), style: style)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Wires Layer

    private func wiresLayer(
        size: CGSize,
        currentGraph: WorkflowGraph,
        nodesByID: [UUID: WorkflowNode]
    ) -> some View {
        let activeEdgeSet = Set(activeSelectionTrace?.traversedEdgeIDs ?? [])
        let insertEdgeID = state.hoveredInsertEdgeID
        let selectedEdgeID = isEditable ? automation.selectedEdgeID : nil
        let currentZoom = state.zoom
        let wireFrom = state.activeWireFrom
        let wireCursor = state.activeWireCursorScreen

        return Canvas { ctx, _ in
            for edge in currentGraph.edges {
                guard let source = nodesByID[edge.fromNode], let target = nodesByID[edge.toNode] else { continue }
                let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
                let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
                let (c1, c2) = WorkflowCanvasGeometry.cubicControlPoints(from: p0, to: p3)

                var path = Path()
                path.move(to: canvasToScreen(p0))
                path.addCurve(to: canvasToScreen(p3), control1: canvasToScreen(c1), control2: canvasToScreen(c2))

                let isCandidateInsert = insertEdgeID == edge.id
                let isSelectedEdge = selectedEdgeID == edge.id
                let isActiveTrace = activeEdgeSet.contains(edge.id)
                let isSourceSkipped = !source.enabled
                let color = Self.portColor(edge.fromPort)

                if isCandidateInsert {
                    ctx.stroke(
                        path,
                        with: .color(LuttyTheme.accent),
                        style: StrokeStyle(lineWidth: max(3.5, 4.0 * currentZoom), lineCap: .round, dash: [8, 5])
                    )
                } else if isSelectedEdge {
                    ctx.stroke(
                        path,
                        with: .color(LuttyTheme.accent.opacity(0.36)),
                        style: StrokeStyle(lineWidth: max(7.0, 8.0 * currentZoom), lineCap: .round)
                    )
                    ctx.stroke(
                        path,
                        with: .color(LuttyTheme.accent),
                        style: StrokeStyle(
                            lineWidth: max(3.0, 3.4 * currentZoom),
                            lineCap: .round,
                            dash: isSourceSkipped ? [6, 4] : []
                        )
                    )
                } else if isSourceSkipped {
                    ctx.stroke(
                        path,
                        with: .color(color.opacity(0.45)),
                        style: StrokeStyle(lineWidth: max(1.6, 1.9 * currentZoom), lineCap: .round, dash: [6, 4])
                    )
                } else if isActiveTrace {
                    ctx.stroke(
                        path,
                        with: .color(LuttyTheme.accent.opacity(0.32)),
                        style: StrokeStyle(lineWidth: max(6.0, 7.0 * currentZoom), lineCap: .round)
                    )
                    ctx.stroke(
                        path,
                        with: .color(LuttyTheme.accent),
                        style: StrokeStyle(lineWidth: max(2.6, 3.0 * currentZoom), lineCap: .round)
                    )
                } else {
                    ctx.stroke(
                        path,
                        with: .color(color.opacity(0.8)),
                        style: StrokeStyle(lineWidth: max(1.8, 2.1 * currentZoom), lineCap: .round)
                    )
                }
            }

            // Live wire creation preview
            if let from = wireFrom,
               let source = nodesByID[from.nodeID],
               let cursorScreen = wireCursor {
                let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: from.port)
                let p3 = screenToCanvas(cursorScreen)
                let (c1, c2) = WorkflowCanvasGeometry.cubicControlPoints(from: p0, to: p3)
                var path = Path()
                path.move(to: canvasToScreen(p0))
                path.addCurve(to: cursorScreen, control1: canvasToScreen(c1), control2: canvasToScreen(c2))
                ctx.stroke(
                    path,
                    with: .color(LuttyTheme.accent),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 4])
                )
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Wire Badges & Drop-Insert Indicator

    private func wireBadgesLayer(
        currentGraph: WorkflowGraph,
        nodesByID: [UUID: WorkflowNode]
    ) -> some View {
        let report = matchingDryRunReport
        let selectedEdgeID = isEditable ? automation.selectedEdgeID : nil

        return ForEach(currentGraph.edges) { edge in
            if let source = nodesByID[edge.fromNode], let target = nodesByID[edge.toNode] {
                let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
                let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
                let midScreen = canvasToScreen(WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3))
                let portLabel = edgePortShortLabel(edge.fromPort, on: source)
                let count: Int? = report.map { $0.edgeCounts[edge.id] ?? 0 }
                let paths = report?.portItems[edge.fromNode]?[edge.fromPort.rawToken] ?? []
                let isSelected = selectedEdgeID == edge.id

                if count != nil || portLabel != nil || isSelected {
                    wireBadgeView(
                        edge: edge,
                        portLabel: portLabel,
                        count: count,
                        paths: paths,
                        sourceTitle: source.displayTitle,
                        isSelected: isSelected
                    )
                    .position(midScreen)
                }
            }
        }
    }

    private func wireBadgeView(
        edge: WorkflowEdge,
        portLabel: String?,
        count: Int?,
        paths: [String],
        sourceTitle: String,
        isSelected: Bool
    ) -> some View {
        let stale = isDryRunStale
        let partial = automation.dryRunRunning
        let text: String = switch (portLabel, count) {
        case (let label?, let c?): partial ? "\(label) · \(c) (partial)" : "\(label) · \(c)"
        case (nil, let c?): partial ? "\(c) (partial)" : "\(c)"
        case (let label?, nil): label
        case (nil, nil): ""
        }
        let tint = isSelected ? LuttyTheme.accent : Self.portColor(edge.fromPort)
        return HStack(spacing: 4) {
            if !text.isEmpty {
                Button {
                    if count != nil {
                        let branchName = portLabel ?? "Output"
                        workspace.selectRoutedWorkflowFiles(paths, branchLabel: branchName, nodeTitle: sourceTitle)
                    } else if isEditable {
                        automation.selectedEdgeID = edge.id
                    }
                } label: {
                    Text(text)
                        .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .optionTooltip(
                    count != nil ? "Select These Files" : "Select Wire",
                    detail: count != nil
                        ? (stale ? "Selects the \(count ?? 0) files that went this way last time. Preview again for current counts."
                                 : "Selects the \(count ?? 0) files that go this way.")
                        : "Then disconnect it here or with ⌫."
                )
            }
            if isSelected && isEditable {
                Button {
                    automation.disconnectGraphEdge(edge.id)
                } label: {
                    HStack(spacing: 3) {
                        if text.isEmpty {
                            Text("Disconnect")
                                .font(LuttyTheme.microFont.weight(.semibold))
                        }
                        Image(systemName: "xmark")
                            .font(LuttyTheme.microFont.weight(.bold))
                    }
                    .foregroundStyle(LuttyTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Disconnect Wire")
                .optionTooltip("Disconnect Wire", detail: "Removes this wire. The nodes stay.")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .opacity(count != nil && stale ? 0.55 : 1.0)
        .background {
            Capsule()
                .fill(LuttyTheme.inspector.opacity(0.95))
                .overlay { Capsule().strokeBorder(tint.opacity(isSelected ? 0.95 : 0.75), lineWidth: isSelected ? 1.5 : 1) }
        }
        .luttyContextMenu(isEnabled: isEditable) {
            let menu = LuttyNativeMenu.menu(title: "Wire")
            LuttyNativeMenu.addItem(to: menu, title: "Disconnect Wire", symbol: "scissors") {
                automation.disconnectGraphEdge(edge.id)
            }
            return menu
        }
    }

    @ViewBuilder
    private func dropInsertPillLayer(
        currentGraph: WorkflowGraph,
        nodesByID: [UUID: WorkflowNode]
    ) -> some View {
        if let insertEdgeID = state.hoveredInsertEdgeID,
           let edge = currentGraph.edges.first(where: { $0.id == insertEdgeID }),
           let source = nodesByID[edge.fromNode],
           let target = nodesByID[edge.toNode] {
            let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
            let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
            let mid = canvasToScreen(WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3))
            Text("Drop to insert")
                .font(LuttyTheme.microFont.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(LuttyTheme.accent))
                .position(x: mid.x, y: mid.y - 20)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Node Cards Layer

    private func nodesLayer(currentGraph: WorkflowGraph) -> some View {
        let visitedSet = Set(activeSelectionTrace?.visitedNodeIDs ?? [])
        let report = matchingDryRunReport
        let titles = styleTitles

        return ForEach(currentGraph.nodes) { node in
            let cardWidth = CGFloat(WorkflowCanvasGeometry.nodeWidth)
            let cardHeight = CGFloat(WorkflowCanvasGeometry.nodeHeight(for: node))
            let isSelected = selectedNodeID == node.id
            let isVisited = visitedSet.contains(node.id)
            let isDropTarget = state.hoveredTargetNodeID == node.id
            let itemCount = report?.nodeCounts[node.id]
            let centerScreen = canvasToScreen(WorkflowPoint(
                x: node.position.x + WorkflowCanvasGeometry.nodeWidth / 2.0,
                y: node.position.y + WorkflowCanvasGeometry.nodeHeight(for: node) / 2.0
            ))

            WorkflowNodeCardView(
                node: node,
                width: cardWidth,
                height: cardHeight,
                isSelected: isSelected,
                isVisited: isVisited,
                isDropTarget: isDropTarget,
                isEditable: isEditable,
                summaryText: nodeCardSummary(for: node, styleTitles: titles),
                itemCount: itemCount,
                branchSummary: report.flatMap { currentGraph.branchDryRunSummary(for: node, in: $0) },
                isDryRunStale: isDryRunStale,
                isDryRunRunning: automation.dryRunRunning,
                onSelect: { setSelectedNodeID(node.id) },
                onInspect: { inspectNode(node.id) },
                onToggleEnabled: { automation.toggleGraphNodeEnabled(node.id) },
                onContextMenu: { makeNodeContextMenu(for: node) },
                onNodeDragChanged: { handleNodeDragChanged(node: node, value: $0) },
                onNodeDragEnded: { handleNodeDragEnded(node: node, value: $0) },
                onWireDragChanged: { handleWireDragChanged(from: node.id, port: $0, value: $1) },
                onWireDragEnded: { handleWireDragEnded(value: $1) }
            )
            .scaleEffect(state.zoom)
            .position(centerScreen)
        }
    }

    private func inspectNode(_ nodeID: UUID) {
        setSelectedNodeID(nodeID)
        LuttySectionRegistry.open("workflows.nodeInspector")
        workspace.showLayoutRegion(.inspector)
        automation.showMiniPreview = true
        workspace.inspectWorkflowNodePreview(nodeID: nodeID)
    }

    private func makeNodeContextMenu(for node: WorkflowNode) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: node.displayTitle)
        LuttyNativeMenu.addItem(
            to: menu,
            title: node.enabled ? "Skip Step (S)" : "Include Step (S)",
            symbol: node.enabled ? "forward.frame" : "play.circle"
        ) {
            automation.toggleGraphNodeEnabled(node.id)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Duplicate (⌘D)", symbol: "plus.square.on.square") {
            automation.duplicateGraphNode(node.id)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Delete and Reconnect (⌫)", symbol: "trash") {
            automation.deleteGraphNode(node.id, healConnections: true)
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Rename…", symbol: "pencil") {
            promptRenameNode(node)
        }
        return menu
    }

    private func nodeCardSummary(for node: WorkflowNode, styleTitles: [String: String]) -> String {
        switch node.kind {
        case .exportPreset(let target):
            var parts = [workspace.exportPresetTitle(for: target.presetID)]
            switch target.kind {
            case .any: parts.append("All Media")
            case .photo: parts.append("Photos")
            case .video: parts.append("Videos")
            }
            if let aspect = target.aspect {
                parts.append(aspect == "set" ? "Fit Aspect" : "Keep Aspect")
            }
            return parts.joined(separator: " · ")
        default:
            return node.parameterSummary(availableStyleTitles: styleTitles)
        }
    }

    private func promptRenameNode(_ node: WorkflowNode) {
        let alert = NSAlert()
        alert.messageText = "Rename \(node.kindNoun)"
        alert.informativeText = "Enter a name for “\(node.displayTitle)”."
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = node.title ?? node.displayTitle
        alert.accessoryView = field
        if alert.runModal() == .alertFirstButtonReturn {
            automation.updateGraphNodeTitle(node.id, title: field.stringValue)
        }
    }

    private func handleNodeDragChanged(node: WorkflowNode, value: DragGesture.Value) {
        guard isEditable, state.activeWireFrom == nil else { return }
        let baseGraph = graph
        if state.draggingNodeID == nil {
            state.draggingNodeID = node.id
            state.dragStartNodeOrigin = baseGraph.node(id: node.id)?.position ?? node.position
            setSelectedNodeID(node.id)
        }
        guard state.draggingNodeID == node.id, let startOrigin = state.dragStartNodeOrigin else { return }
        let proposed = WorkflowPoint(
            x: startOrigin.x + Double(value.translation.width / state.zoom),
            y: startOrigin.y + Double(value.translation.height / state.zoom)
        )
        let snapped = WorkflowCanvasSnapping.snappedPosition(proposed, draggingNodeID: node.id, in: baseGraph)
        state.activeGuides = snapped.guides
        state.draggingPosition = snapped.position

        if !node.isInput {
            let center = WorkflowPoint(
                x: snapped.position.x + WorkflowCanvasGeometry.nodeWidth / 2.0,
                y: snapped.position.y + WorkflowCanvasGeometry.nodeHeight(for: node) / 2.0
            )
            let nearest = WorkflowCanvasGeometry.nearestEdge(
                to: center,
                in: baseGraph,
                excludingIncidentTo: node.id
            )
            state.hoveredInsertEdgeID = nearest?.edge.id
        } else {
            state.hoveredInsertEdgeID = nil
        }
    }

    private func handleNodeDragEnded(node: WorkflowNode, value: DragGesture.Value) {
        guard isEditable, state.draggingNodeID == node.id else { return }
        let baseGraph = graph
        let startOrigin = state.dragStartNodeOrigin ?? baseGraph.node(id: node.id)?.position ?? node.position
        let proposed = WorkflowPoint(
            x: startOrigin.x + Double(value.translation.width / state.zoom),
            y: startOrigin.y + Double(value.translation.height / state.zoom)
        )
        let snapped = WorkflowCanvasSnapping.snappedPosition(proposed, draggingNodeID: node.id, in: baseGraph)
        let spliceEdge = state.hoveredInsertEdgeID

        state.resetTransientDrag()

        if let spliceEdge, !node.isInput {
            automation.spliceExistingGraphNodeOntoEdge(
                node.id,
                ontoEdge: spliceEdge,
                position: snapped.position
            )
        } else {
            automation.commitMoveGraphNode(node.id, to: snapped.position)
        }
    }

    private func handleWireDragChanged(from sourceNodeID: UUID, port: WorkflowPort, value: DragGesture.Value) {
        guard isEditable else { return }
        state.activeWireFrom = (sourceNodeID, port)
        state.activeWireCursorScreen = value.location
        state.hoveredTargetNodeID = findDropInputNode(nearScreen: value.location, excluding: sourceNodeID)
    }

    private func handleWireDragEnded(value: DragGesture.Value) {
        guard isEditable, let from = state.activeWireFrom else { return }
        let targetID = findDropInputNode(nearScreen: value.location, excluding: from.nodeID)
        state.activeWireFrom = nil
        state.activeWireCursorScreen = nil
        state.hoveredTargetNodeID = nil
        if let targetID {
            automation.connectGraphPort(from: from.nodeID, port: from.port, to: targetID)
        }
    }

    private func findDropInputNode(nearScreen screenPoint: CGPoint, excluding sourceID: UUID) -> UUID? {
        var best: (id: UUID, distance: CGFloat)?
        for candidate in graph.nodes where !candidate.isInput && candidate.id != sourceID {
            let inputScreen = canvasToScreen(WorkflowCanvasGeometry.inputPortPosition(for: candidate))
            let dist = hypot(screenPoint.x - inputScreen.x, screenPoint.y - inputScreen.y)
            if dist <= 24 {
                if best == nil || dist < best!.distance {
                    best = (candidate.id, dist)
                }
            }
        }
        return best?.id
    }

    // MARK: - Overlays: Mini-Map (bottom-right) & Mini Preview (bottom-left)

    private func overlaysLayer(
        size: CGSize,
        currentGraph: WorkflowGraph,
        nodesByID: [UUID: WorkflowNode]
    ) -> some View {
        ZStack {
            if let scanNotice = automation.dryRunPartialNotice {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(scanNotice)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    Capsule()
                        .fill(LuttyTheme.inspector.opacity(0.95))
                        .overlay { Capsule().strokeBorder(LuttyTheme.accent.opacity(0.55), lineWidth: 1) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
            } else if isDryRunStale {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.warning)
                    Text("Flow counts are out of date")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                    Button("Preview again") {
                        workspace.runWorkflowDryRun()
                    }
                    .buttonStyle(.plain)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    Capsule()
                        .fill(LuttyTheme.inspector.opacity(0.95))
                        .overlay { Capsule().strokeBorder(LuttyTheme.warning.opacity(0.45), lineWidth: 1) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
            }

            if automation.showMiniPreview, let selection = workspace.selection {
                let preview: WorkflowNodeMiniPreview? = {
                    guard let p = automation.inspectedNodePreview,
                          p.source == selection,
                          p.workflowID == displayedWorkflow?.id,
                          p.nodeID == selectedNodeID else { return nil }
                    return p
                }()
                WorkflowMiniPreviewCard(
                    selection: selection,
                    preview: preview,
                    fallbackImage: workspace.hidesRawThumbnail(for: selection) ? nil : workspace.posters.images[selection],
                    selectedNodeID: selectedNodeID,
                    onRefresh: { workspace.inspectWorkflowNodePreview(nodeID: $0) },
                    onHide: { automation.showMiniPreview = false }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(12)
            }
            if state.showMiniMap {
                miniMapView(viewportSize: size, currentGraph: currentGraph, nodesByID: nodesByID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(12)
            }
        }
    }

    private func miniMapView(
        viewportSize: CGSize,
        currentGraph: WorkflowGraph,
        nodesByID: [UUID: WorkflowNode]
    ) -> some View {
        let mapSize = CGSize(width: 156, height: 96)
        let bounds = WorkflowCanvasViewport.contentBounds(for: currentGraph, padding: 80)
        let contentW = max(1.0, bounds.maxX - bounds.minX)
        let contentH = max(1.0, bounds.maxY - bounds.minY)
        let scale = min((Double(mapSize.width) - 12) / contentW, (Double(mapSize.height) - 12) / contentH)
        let offsetX = (Double(mapSize.width) - contentW * scale) / 2.0 - bounds.minX * scale
        let offsetY = (Double(mapSize.height) - contentH * scale) / 2.0 - bounds.minY * scale
        let visitedSet = Set(activeSelectionTrace?.visitedNodeIDs ?? [])

        return Canvas { ctx, _ in
            for edge in currentGraph.edges {
                guard let src = nodesByID[edge.fromNode], let dst = nodesByID[edge.toNode] else { continue }
                let p0 = WorkflowCanvasGeometry.outputPortPosition(for: src, port: edge.fromPort)
                let p3 = WorkflowCanvasGeometry.inputPortPosition(for: dst)
                var path = Path()
                path.move(to: CGPoint(x: p0.x * scale + offsetX, y: p0.y * scale + offsetY))
                path.addLine(to: CGPoint(x: p3.x * scale + offsetX, y: p3.y * scale + offsetY))
                ctx.stroke(path, with: .color(Color.white.opacity(0.25)), lineWidth: 1)
            }

            for node in currentGraph.nodes {
                let rect = CGRect(
                    x: node.position.x * scale + offsetX,
                    y: node.position.y * scale + offsetY,
                    width: max(5, WorkflowCanvasGeometry.nodeWidth * scale),
                    height: max(3, WorkflowCanvasGeometry.nodeHeight(for: node) * scale)
                )
                let color: Color = if selectedNodeID == node.id {
                    LuttyTheme.accent
                } else if visitedSet.contains(node.id) {
                    LuttyTheme.success
                } else {
                    Color.white.opacity(0.6)
                }
                ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
            }

            // Current viewport rectangle in minimap coordinates
            let topLeftWorld = screenToCanvas(.zero)
            let bottomRightWorld = screenToCanvas(CGPoint(x: viewportSize.width, y: viewportSize.height))
            let viewRect = CGRect(
                x: topLeftWorld.x * scale + offsetX,
                y: topLeftWorld.y * scale + offsetY,
                width: max(8, (bottomRightWorld.x - topLeftWorld.x) * scale),
                height: max(6, (bottomRightWorld.y - topLeftWorld.y) * scale)
            )
            ctx.stroke(Path(roundedRect: viewRect, cornerRadius: 2), with: .color(LuttyTheme.accent.opacity(0.9)), lineWidth: 1.2)
        }
        .frame(width: mapSize.width, height: mapSize.height)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.inspector.opacity(0.9))
                .overlay { RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.divider, lineWidth: 1) }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let worldX = (Double(value.location.x) - offsetX) / scale
                    let worldY = (Double(value.location.y) - offsetY) / scale
                    state.panOffset = CGSize(
                        width: viewportSize.width / 2.0 - CGFloat(worldX) * state.zoom,
                        height: viewportSize.height / 2.0 - CGFloat(worldY) * state.zoom
                    )
                }
        )
    }

    // MARK: - Visual Styling Helpers

    fileprivate static func portColor(_ port: WorkflowPort) -> Color {
        switch port {
        case .trueBranch: return LuttyTheme.success
        case .falseBranch: return LuttyTheme.warning
        case .elseBranch: return .purple
        case .route(let idx):
            let palette: [Color] = [.cyan, .mint, .yellow, .pink, .indigo, .teal]
            return palette[idx % palette.count]
        case .out, .in:
            return LuttyTheme.secondary
        }
    }

    fileprivate static func outputPortLabel(_ port: WorkflowPort, on node: WorkflowNode) -> String {
        switch port {
        case .out, .in: return "Out"
        case .trueBranch: return "True"
        case .falseBranch: return "False"
        case .elseBranch: return "Else"
        case .route: return node.portDisplayLabel(for: port)
        }
    }

    private func edgePortShortLabel(_ port: WorkflowPort, on source: WorkflowNode) -> String? {
        switch port {
        case .out, .in: return nil
        case .trueBranch: return "True"
        case .falseBranch: return "False"
        case .elseBranch: return "Else"
        case .route: return source.portDisplayLabel(for: port)
        }
    }

    fileprivate static func nodeIcon(for kind: WorkflowNode.Kind) -> String {
        switch kind {
        case .input: "tray.and.arrow.down"
        case .step: "slider.horizontal.3"
        case .ifElse: "arrow.triangle.branch"
        case .switchRoute: "point.3.connected.trianglepath.dotted"
        case .filter: "line.3.horizontal.decrease.circle"
        case .merge: "arrow.triangle.merge"
        case .exportPreset: "square.and.arrow.up"
        case .audioMatch: "waveform"
        case .unify: "film.stack"
        case .composite: "rectangle.3.group"
        }
    }

    fileprivate static func nodeTint(for kind: WorkflowNode.Kind) -> Color {
        switch kind {
        case .input: LuttyTheme.accent
        case .step: LuttyTheme.primary
        case .ifElse: LuttyTheme.success
        case .switchRoute: .cyan
        case .filter: LuttyTheme.warning
        case .merge: .purple
        case .exportPreset: .pink
        case .audioMatch: .teal
        case .unify: .indigo
        case .composite: .mint
        }
    }

    fileprivate static func preflightColor(_ status: WorkflowNodePreflight) -> Color {
        switch status {
        case .onDevice: LuttyTheme.success
        case .requiresVideo: LuttyTheme.accent
        case .warning: LuttyTheme.warning
        case .bypassed: LuttyTheme.secondary
        }
    }
}

// MARK: - Extracted Toolbar Menus

private struct WorkflowAddNodeMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let isEditable: Bool

    var body: some View {
        Menu {
            Menu {
                ForEach(WorkflowQuickStepPreset.allCases) { preset in
                    Button {
                        if let step = try? preset.makeStep() {
                            automation.addGraphNode(.step(step))
                        }
                    } label: {
                        Label(preset.title, systemImage: preset.symbol)
                    }
                }
                if !workspace.workflow.recipes.isEmpty {
                    Divider()
                    Menu {
                        ForEach(workspace.workflow.recipes) { recipe in
                            Button(recipe.name) {
                                if let step = try? workspace.makeWorkflowStep(from: recipe) {
                                    automation.addGraphNode(.step(step))
                                }
                            }
                        }
                    } label: {
                        Label("Apply Saved Recipe…", systemImage: "doc.text")
                    }
                }
                if !workspace.customStyles.isEmpty {
                    Menu {
                        ForEach(workspace.customStyles) { customStyle in
                            Button(customStyle.name) {
                                if let step = try? workspace.makeWorkflowStep(from: customStyle) {
                                    automation.addGraphNode(.step(step))
                                }
                            }
                        }
                    } label: {
                        Label("Apply Custom Style…", systemImage: "camera.filters")
                    }
                }
                if let selection = workspace.selection {
                    Divider()
                    Button {
                        workspace.beginWorkflowRecording(on: selection)
                    } label: {
                        Label("Record Steps…", systemImage: "record.circle")
                    }
                }
            } label: {
                Label("Add Step…", systemImage: "slider.horizontal.3")
            }

            Divider()

            Button {
                automation.addGraphNode(.ifElse(.predicate(.orientation(.equals, .portrait))))
            } label: {
                Label("If / Else Branch", systemImage: "arrow.triangle.branch")
            }

            Button {
                automation.addGraphNode(.switchRoute([
                    WorkflowRouteCase(label: "Photo", condition: .predicate(.mediaKind(.equals, .photo))),
                    WorkflowRouteCase(label: "Video", condition: .predicate(.mediaKind(.equals, .video))),
                ]))
            } label: {
                Label("Switch", systemImage: "point.3.connected.trianglepath.dotted")
            }

            Button {
                automation.addGraphNode(.filter(.not(.predicate(.cullMark(.equals, [.reject])))))
            } label: {
                Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
            }

            Button {
                automation.addGraphNode(.merge)
            } label: {
                Label("Merge", systemImage: "arrow.triangle.merge")
            }

            Button {
                automation.addGraphNode(
                    .exportPreset(WorkflowExportTarget(presetID: "youtube-4k", kind: .any)),
                    title: "Export Preset"
                )
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
        } label: {
            PreviewTopStripMenuLabel(title: "Add", systemImage: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!isEditable)
        .opacity(isEditable ? 1 : 0.38)
        .accessibilityLabel("Add Node")
        .optionTooltip("Add Node", detail: "Adds a step, branch, switch, filter, merge or export to the graph.")
    }
}

private struct WorkflowCanvasViewMenu: View {
    @ObservedObject var automation: AutomationWorkspace
    let zoom: CGFloat
    let isEditable: Bool
    @Binding var showMiniMap: Bool
    let onFitGraph: () -> Void
    let onSetZoom: (CGFloat) -> Void

    var body: some View {
        let percent = Int((zoom * 100).rounded())
        LuttyTitleMenu(
            "View",
            detail: "Undo, Redo, Tidy, Fit, Zoom (\(percent)%), Minimap, and Mini Preview.",
            accessibilityLabel: "View (\(percent)%)"
        ) {
            Button {
                automation.undoGraph()
            } label: {
                Label(automation.undoGraphTitle ?? "Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!automation.canUndoGraph)

            Button {
                automation.redoGraph()
            } label: {
                Label(automation.redoGraphTitle ?? "Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(!automation.canRedoGraph)

            Divider()

            Button {
                automation.tidyGraphLayout()
                onFitGraph()
            } label: {
                Label("Tidy Layout", systemImage: "rectangle.3.group")
            }
            .disabled(!isEditable)

            Button(action: onFitGraph) {
                Label("Fit Graph", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            Divider()

            Button { onSetZoom(zoom * 1.2) } label: {
                Label("Zoom In", systemImage: "plus.magnifyingglass")
            }
            Button { onSetZoom(zoom / 1.2) } label: {
                Label("Zoom Out", systemImage: "minus.magnifyingglass")
            }
            Button { onSetZoom(1.0) } label: {
                if percent == 100 {
                    Label("Actual Size (100%)", systemImage: "checkmark")
                } else {
                    Text("Actual Size (100%) — now \(percent)%")
                }
            }

            Divider()

            Button {
                showMiniMap.toggle()
            } label: {
                if showMiniMap {
                    Label("Minimap", systemImage: "checkmark")
                } else {
                    Text("Minimap")
                }
            }

            Button {
                automation.showMiniPreview.toggle()
            } label: {
                if automation.showMiniPreview {
                    Label("Mini Preview", systemImage: "checkmark")
                } else {
                    Text("Mini Preview")
                }
            }
        }
        .fixedSize()
    }
}

// MARK: - Extracted Node Card

private struct WorkflowNodeCardView: View {
    let node: WorkflowNode
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isVisited: Bool
    let isDropTarget: Bool
    let isEditable: Bool
    let summaryText: String
    let itemCount: Int?
    let branchSummary: String?
    let isDryRunStale: Bool
    let isDryRunRunning: Bool
    let onSelect: @MainActor () -> Void
    let onInspect: () -> Void
    let onToggleEnabled: () -> Void
    let onContextMenu: @MainActor () -> NSMenu
    let onNodeDragChanged: (DragGesture.Value) -> Void
    let onNodeDragEnded: (DragGesture.Value) -> Void
    let onWireDragChanged: (WorkflowPort, DragGesture.Value) -> Void
    let onWireDragEnded: (WorkflowPort, DragGesture.Value) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let ports = node.allowedOutgoingPorts
        let isConditionNode: Bool = switch node.kind {
        case .ifElse, .filter: true
        default: false
        }

        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 5) {
                WorkflowNodeCardHeader(
                    node: node,
                    isEditable: isEditable,
                    onToggleEnabled: onToggleEnabled
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(summaryText)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                        .truncationMode(isConditionNode ? .middle : .tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .optionTooltip(node.displayTitle, detail: summaryText)
                    if let branchSummary {
                        Text(isDryRunRunning ? "\(branchSummary) · partial" : branchSummary)
                            .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(LuttyTheme.accent.opacity(0.14)))
                            .opacity(isDryRunStale ? 0.55 : 1.0)
                    } else if let itemCount {
                        let countLabel = "\(itemCount) \(itemCount == 1 ? "file" : "files")" + (isDryRunRunning ? " · partial" : "")
                        Text(countLabel)
                            .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                            .foregroundStyle(LuttyTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(LuttyTheme.accent.opacity(0.14)))
                            .opacity(isDryRunStale ? 0.55 : 1.0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, ports.count > 1 ? 88 : 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(width: width, height: height, alignment: .topLeading)
            .background {
                WorkflowNodeCardBackground(
                    isEnabled: node.enabled,
                    isSelected: isSelected,
                    isVisited: isVisited
                )
            }
            .opacity(node.enabled ? 1.0 : 0.55)
            .contentShape(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            .onTapGesture(count: 2, perform: onInspect)
            .onTapGesture(count: 1, perform: onSelect)
            // Tab reaches every node. Space selects it, so the canvas keys act on it; Return opens it.
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .luttyKeyboardFocusRing(focused)
            .luttyOwnsKeys([.space, .returnKey], focused: focused)
            .onKeyPress(keys: [.space, .return]) { press in
                guard press.modifiers.isEmpty else { return .ignored }
                if press.key == .return { onInspect() } else { onSelect() }
                return .handled
            }
            .accessibilityLabel(node.displayTitle)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                onSelect()
            }
            .accessibilityAction(named: Text("Inspect Node")) {
                onInspect()
            }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(WorkflowNodeCanvas.canvasSpace))
                    .onChanged(onNodeDragChanged)
                    .onEnded(onNodeDragEnded)
            )
            .luttyContextMenu(
                isEnabled: isEditable && !node.isInput,
                onOpen: onSelect,
                makeMenu: onContextMenu
            )

            WorkflowNodePortsOverlay(
                node: node,
                ports: ports,
                width: width,
                height: height,
                isDropTarget: isDropTarget,
                onWireDragChanged: onWireDragChanged,
                onWireDragEnded: onWireDragEnded
            )
        }
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(node.inspectorMastheadTitle), \(node.enabled ? "Active" : "Skipped")")
        .accessibilityValue(summaryText)
    }
}

private struct WorkflowNodeCardHeader: View {
    let node: WorkflowNode
    let isEditable: Bool
    let onToggleEnabled: () -> Void

    var body: some View {
        let preflight = node.preflightStatus
        let pillForeground: Color = node.enabled ? LuttyTheme.secondary : LuttyTheme.warning
        let pillFill: Color = node.enabled ? LuttyTheme.raised.opacity(0.6) : LuttyTheme.warning.opacity(0.18)
        let pillStroke: Color = node.enabled ? LuttyTheme.divider : LuttyTheme.warning.opacity(0.55)

        HStack(spacing: 5) {
            Image(systemName: WorkflowNodeCanvas.nodeIcon(for: node.kind))
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(WorkflowNodeCanvas.nodeTint(for: node.kind))
                .accessibilityHidden(true)
            Text(node.displayTitle)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
            Spacer(minLength: 2)
            if preflight != .bypassed && preflight != .onDevice {
                Image(systemName: preflight.symbolName)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(WorkflowNodeCanvas.preflightColor(preflight))
                    .optionTooltip(preflight == .requiresVideo ? preflight.displayTitle : "Check This Step",
                                   detail: preflight == .requiresVideo
                                       ? "This step changes videos only."
                                       : preflight.displayTitle)
                    .accessibilityLabel(preflight.displayTitle)
            }
            if !node.isInput {
                Button(action: onToggleEnabled) {
                    Text(node.enabled ? "Skip" : "Skipped")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(pillForeground)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            Capsule()
                                .fill(pillFill)
                                .overlay {
                                    Capsule().strokeBorder(pillStroke, lineWidth: 1)
                                }
                        }
                        // A 24 pt target that doesn't make the header taller.
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                        .padding(.vertical, -4)
                }
                .buttonStyle(.plain)
                .disabled(!isEditable)
                .accessibilityLabel(node.enabled ? "Skip \(node.displayTitle)" : "Include \(node.displayTitle)")
                .accessibilityValue(node.enabled ? "Active" : "Skipped")
                .optionTooltip(node.enabled ? "Skip Step" : "Include Step",
                               detail: node.enabled ? "Leaves this step out of runs without deleting it. S does the same."
                                   : "Puts this step back into runs. S does the same.")
                .accessibilityIdentifier("lutty.workflows.nodeSkip.\(node.id.uuidString)")
            }
        }
    }
}

private struct WorkflowNodeCardBackground: View {
    let isEnabled: Bool
    let isSelected: Bool
    let isVisited: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
        let shadowColor: Color = isVisited ? LuttyTheme.success.opacity(0.22) : Color.black.opacity(0.32)
        shape
            .fill(LuttyTheme.inspector)
            .overlay {
                if !isEnabled {
                    shape.strokeBorder(LuttyTheme.divider, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                } else if isSelected {
                    shape.strokeBorder(LuttyTheme.accent, lineWidth: 2)
                } else if isVisited {
                    shape.strokeBorder(LuttyTheme.success.opacity(0.75), lineWidth: 1.6)
                } else {
                    shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
                }
            }
            .shadow(color: shadowColor, radius: isVisited ? 8 : 4)
    }
}

private struct WorkflowNodePortsOverlay: View {
    let node: WorkflowNode
    let ports: [WorkflowPort]
    let width: CGFloat
    let height: CGFloat
    let isDropTarget: Bool
    let onWireDragChanged: (WorkflowPort, DragGesture.Value) -> Void
    let onWireDragEnded: (WorkflowPort, DragGesture.Value) -> Void

    var body: some View {
        let inputFill: Color = isDropTarget ? LuttyTheme.accent : LuttyTheme.raised
        let inputStroke: Color = isDropTarget ? Color.white : LuttyTheme.secondary
        let inputSize: CGFloat = isDropTarget ? 15 : 11
        let inputStrokeWidth: CGFloat = isDropTarget ? 2 : 1.4

        ZStack(alignment: .topLeading) {
            // Input port dot (left center, except `.input`)
            if !node.isInput {
                Circle()
                    .fill(inputFill)
                    .overlay {
                        Circle().strokeBorder(inputStroke, lineWidth: inputStrokeWidth)
                    }
                    .frame(width: inputSize, height: inputSize)
                    .position(x: 0, y: height / 2.0)
                    .allowsHitTesting(false)
            }

            // Output port dots (right side, strictly centered on `WorkflowCanvasGeometry.outputPortPosition`)
            ForEach(ports, id: \.self) { port in
                let portPos = WorkflowCanvasGeometry.outputPortPosition(for: node, port: port)
                let localY = CGFloat(portPos.y - node.position.y)
                let tint = WorkflowNodeCanvas.portColor(port)
                let label = WorkflowNodeCanvas.outputPortLabel(port, on: node)

                if ports.count > 1 {
                    Text(label)
                        .font(LuttyTheme.microFont.weight(.semibold))
                        // The dot carries the colour; the words stay readable.
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 84, alignment: .trailing)
                        .position(x: width - 52, y: localY)
                        .allowsHitTesting(false)
                }

                Circle()
                    .fill(tint)
                    .overlay { Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 1) }
                    .frame(width: 11, height: 11)
                    .padding(6)
                    .contentShape(Circle())
                    .position(x: width, y: localY)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named(WorkflowNodeCanvas.canvasSpace))
                            .onChanged { onWireDragChanged(port, $0) }
                            .onEnded { onWireDragEnded(port, $0) }
                    )
                    .accessibilityLabel("\(node.displayTitle) \(label) output port")
            }
        }
        .frame(width: width, height: height)
    }
}

// MARK: - Extracted Mini Preview Card

private struct WorkflowMiniPreviewCard: View {
    let selection: URL
    let preview: WorkflowNodeMiniPreview?
    let fallbackImage: CGImage?
    let selectedNodeID: UUID?
    let onRefresh: (UUID) -> Void
    let onHide: () -> Void

    var body: some View {
        let image = preview?.image ?? fallbackImage
        let statusText: String = if let preview {
            "\(preview.nodeTitle): \(preview.statusLabel)"
        } else {
            selectedNodeID != nil ? "Double-click node to inspect" : "Active media"
        }

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(selection.itemName)
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if let nodeID = selectedNodeID {
                    Button {
                        onRefresh(nodeID)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh node preview")
                    .optionTooltip("Refresh Node Preview", detail: "Re-render the mini preview for the selected workflow node.")
                }
                LuttyCloseButton(label: "Hide mini preview", detail: "The View menu shows it again.", action: onHide)
            }

            ZStack {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(Color.black.opacity(0.65))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                } else {
                    Image(systemName: GradeEngine.isVideo(selection) ? "film" : "photo")
                        .font(LuttyTheme.sectionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                Circle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 6, height: 6)
                Text(statusText)
                    .font(LuttyTheme.microFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(width: 208, height: 140)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.inspector.opacity(0.94))
                .overlay { RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.divider, lineWidth: 1) }
                .shadow(color: Color.black.opacity(0.45), radius: 8)
        }
        .contentShape(RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .onTapGesture {}
        .gesture(DragGesture(minimumDistance: 2))
    }
}
