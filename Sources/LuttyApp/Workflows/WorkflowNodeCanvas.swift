import AppKit
import Foundation
import LuttyCore
import SwiftUI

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
            guard event.window?.isKeyWindow == true else { return event }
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
    private static let canvasSpace = "luttyWorkflowCanvas"

    private var isBatchInspectMode: Bool { workspace.page == .batch }
    private var isEditable: Bool { !isBatchInspectMode && automation.canEdit && !automation.running }

    private var displayedWorkflow: AutomationWorkflow? {
        isBatchInspectMode ? automation.batchWorkflow : automation.draft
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
        get { isBatchInspectMode ? automation.selectedBatchNodeID : automation.selectedNodeID }
    }

    private func setSelectedNodeID(_ id: UUID?) {
        if isBatchInspectMode {
            automation.selectedBatchNodeID = id
        } else {
            automation.selectedNodeID = id
        }
    }

    private var matchingDryRunReport: WorkflowDryRunReport? {
        guard let workflow = displayedWorkflow,
              automation.dryRunWorkflowID == workflow.id else { return nil }
        return automation.dryRunReport
    }

    private var activeSelectionTrace: WorkflowItemTrace? {
        guard let selection = workspace.selection,
              let report = matchingDryRunReport else { return nil }
        let key = LibraryPathKey.normalizedFilePath(selection.path)
        return report.itemTraces.first { LibraryPathKey.normalizedFilePath($0.file) == key }
    }

    private var styleTitles: [String: String] {
        workspace.workflowStyleTitles
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            if let error = automation.graphError, !isBatchInspectMode {
                errorBanner(error)
            }
            if isBatchInspectMode, displayedWorkflow == nil {
                batchEmptyState
            } else {
                canvasBody
            }
        }
        .background(LuttyTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.workflows.graphCanvas")
    }

    // MARK: - Top Toolbar

    private var toolbar: some View {
        let targetCount = workspace.workflowDryRunTargets.count
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if isBatchInspectMode {
                    if let wf = displayedWorkflow {
                        Label(wf.name, systemImage: Page.automation.icon)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
                    }
                    previewFlowButton(targetCount: targetCount)
                    toolbarButton("Fit", icon: "arrow.up.left.and.arrow.down.right") { fitGraph() }
                    zoomCluster
                    miniPreviewToggleButton
                    if displayedWorkflow != nil {
                        LuttyIconButton(
                            title: "Edit in Workflows",
                            systemImage: "pencil",
                            detail: "Open this workflow in Workflows › Graph for editing.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            workspace.openBatchWorkflowInGraphEditor(selectingNodeID: automation.selectedBatchNodeID)
                        }
                    }
                    Spacer(minLength: 8)
                    viewModeToggle(selection: $automation.batchViewMode)
                } else {
                    addStepMenu
                    toolbarButton("+ If / Else", icon: "arrow.triangle.branch") {
                        automation.addGraphNode(.ifElse(.predicate(.orientation(.equals, .portrait))))
                    }
                    .disabled(!isEditable)
                    toolbarButton("+ Switch", icon: "point.3.connected.trianglepath.dotted") {
                        automation.addGraphNode(.switchRoute([
                            WorkflowRouteCase(label: "Photo", condition: .predicate(.mediaKind(.equals, .photo))),
                            WorkflowRouteCase(label: "Video", condition: .predicate(.mediaKind(.equals, .video))),
                        ]))
                    }
                    .disabled(!isEditable)
                    toolbarButton("+ Filter", icon: "line.3.horizontal.decrease.circle") {
                        automation.addGraphNode(.filter(.not(.predicate(.cullMark(.equals, [.reject])))))
                    }
                    .disabled(!isEditable)
                    toolbarButton("+ Merge", icon: "arrow.triangle.merge") {
                        automation.addGraphNode(.merge)
                    }
                    .disabled(!isEditable)
                    toolbarButton("+ Export", icon: "square.and.arrow.up") {
                        automation.addGraphNode(
                            .exportPreset(WorkflowExportTarget(presetID: "youtube-4k", kind: .any)),
                            title: "Export Preset"
                        )
                    }
                    .disabled(!isEditable)

                    if let selectedEdgeID = automation.selectedEdgeID {
                        toolbarButton("Disconnect", icon: "scissors") {
                            automation.disconnectGraphEdge(selectedEdgeID)
                        }
                        .disabled(!isEditable)
                        .help("Disconnect the selected wire (⌫).")
                    }

                    Divider().frame(height: 18)

                    LuttyIconButton(
                        title: automation.undoGraphTitle ?? "Undo",
                        systemImage: "arrow.uturn.backward",
                        detail: automation.undoGraphTitle ?? "Undo graph edit"
                    ) {
                        automation.undoGraph()
                    }
                    .disabled(!automation.canUndoGraph)

                    LuttyIconButton(
                        title: automation.redoGraphTitle ?? "Redo",
                        systemImage: "arrow.uturn.forward",
                        detail: automation.redoGraphTitle ?? "Redo graph edit"
                    ) {
                        automation.redoGraph()
                    }
                    .disabled(!automation.canRedoGraph)

                    Divider().frame(height: 18)

                    previewFlowButton(targetCount: targetCount)

                    toolbarButton("Tidy", icon: "rectangle.3.group") {
                        automation.tidyGraphLayout()
                        fitGraph()
                    }
                    .disabled(!isEditable)

                    toolbarButton("Fit", icon: "arrow.up.left.and.arrow.down.right") { fitGraph() }
                    zoomCluster
                    miniPreviewToggleButton
                    Spacer(minLength: 8)
                    viewModeToggle(selection: $automation.viewMode)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(LuttyTheme.inspector)
    }

    private var addStepMenu: some View {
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
            if let selection = workspace.selection {
                Divider()
                Button {
                    workspace.beginWorkflowRecording(on: selection)
                } label: {
                    Label("Record New Step…", systemImage: "record.circle")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text("Add Step")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.accent)
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!isEditable)
    }

    private func previewFlowButton(targetCount: Int) -> some View {
        Button {
            workspace.runWorkflowDryRun()
        } label: {
            HStack(spacing: 5) {
                if automation.dryRunRunning {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "play.circle")
                        .font(.system(size: 12, weight: .medium))
                }
                Text("Preview Flow (\(targetCount))")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .background { LuttyTheme.optionSurface(selected: matchingDryRunReport != nil, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(targetCount == 0 || automation.dryRunRunning || displayedWorkflow == nil)
        .help("Evaluate routing across the active media targets without changing any files.")
    }

    private var zoomCluster: some View {
        HStack(spacing: 2) {
            Button { setZoom(state.zoom / 1.2) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom Out")

            Button { setZoom(1.0) } label: {
                Text("\(Int((state.zoom * 100).rounded()))%")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .frame(minWidth: 38, minHeight: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reset Zoom to 100%")

            Button { setZoom(state.zoom * 1.2) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom In")
        }
        .foregroundStyle(LuttyTheme.primary)
        .padding(.horizontal, 3)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
    }

    private var miniPreviewToggleButton: some View {
        Button {
            automation.showMiniPreview.toggle()
        } label: {
            Image(systemName: automation.showMiniPreview ? "rectangle.inset.bottomleft.filled" : "rectangle.bottomthird.inset.filled")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(automation.showMiniPreview ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: 28, height: 28)
                .background { LuttyTheme.optionSurface(selected: automation.showMiniPreview, cornerRadius: 6) }
        }
        .buttonStyle(.plain)
        .help(automation.showMiniPreview ? "Hide mini preview" : "Show mini preview")
        .accessibilityLabel("Toggle Mini Preview")
    }

    private func toolbarButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func viewModeToggle(selection: Binding<WorkflowViewMode>) -> some View {
        LuttySegments(
            title: "View Mode",
            selection: selection,
            choices: WorkflowViewMode.allCases.map { .init($0, $0.title) },
            showsTitle: true,
            symbol: { $0.symbol }
        )
        .frame(width: 146)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(error)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                automation.clearGraphError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Graph Error")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.14))
    }

    private var batchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 32))
                .foregroundStyle(LuttyTheme.secondary)
            Text("Choose a saved workflow in Batch › Apply › Workflow to inspect its pipeline graph.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            LuttyIconButton(
                title: "Open Workflows",
                systemImage: Page.automation.icon,
                detail: "Switch to Workflows to build or edit a workflow graph.",
                prominent: true,
                showsTitle: true
            ) {
                automation.viewMode = .graph
                workspace.page = .automation
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    }

    private func fitIfWorkflowChanged(size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        state.lastFittedWorkflowID = displayedWorkflow?.id
        fitGraph(size: size)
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
                let color = portColor(edge.fromPort)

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
                        style: StrokeStyle(lineWidth: max(3.0, 3.4 * currentZoom), lineCap: .round)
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
        let text: String = switch (portLabel, count) {
        case (let label?, let c?): "\(label) · \(c)"
        case (nil, let c?): "\(c)"
        case (let label?, nil): label
        case (nil, nil): ""
        }
        let tint = isSelected ? LuttyTheme.accent : portColor(edge.fromPort)
        return HStack(spacing: 4) {
            if !text.isEmpty {
                Button {
                    if count != nil {
                        let routeName = portLabel.map { "\(sourceTitle) (\($0))" } ?? sourceTitle
                        workspace.selectRoutedWorkflowFiles(paths, label: routeName)
                    } else if isEditable {
                        automation.selectedEdgeID = edge.id
                    }
                } label: {
                    Text(text)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                }
                .buttonStyle(.plain)
                .help(count != nil ? "Click to select the \(count ?? 0) files routed along this branch." : "Click to select wire")
            }
            if isSelected && isEditable {
                Button {
                    automation.disconnectGraphEdge(edge.id)
                } label: {
                    HStack(spacing: 3) {
                        if text.isEmpty {
                            Text("Disconnect")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(LuttyTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Disconnect Wire")
                .help("Disconnect wire (⌫)")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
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
                .font(.system(size: 10, weight: .semibold))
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

            nodeCard(
                node: node,
                width: cardWidth,
                height: cardHeight,
                isSelected: isSelected,
                isVisited: isVisited,
                isDropTarget: isDropTarget,
                itemCount: itemCount,
                styleTitles: titles
            )
            .scaleEffect(state.zoom)
            .position(centerScreen)
        }
    }

    private func nodeCard(
        node: WorkflowNode,
        width: CGFloat,
        height: CGFloat,
        isSelected: Bool,
        isVisited: Bool,
        isDropTarget: Bool,
        itemCount: Int?,
        styleTitles: [String: String]
    ) -> some View {
        let preflight = node.preflightStatus
        let ports = node.allowedOutgoingPorts

        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: nodeIcon(for: node.kind))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(nodeTint(for: node.kind))
                    Text(node.displayTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: preflight.symbolName)
                        .font(.system(size: 11))
                        .foregroundStyle(preflightColor(preflight))
                        .help(preflight.displayTitle)
                    if !node.isInput {
                        Button {
                            automation.toggleGraphNodeEnabled(node.id)
                        } label: {
                            Image(systemName: node.enabled ? "power.circle.fill" : "pause.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(node.enabled ? Color.green.opacity(0.85) : LuttyTheme.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(!isEditable)
                        .accessibilityLabel(node.enabled ? "Bypass \(node.displayTitle)" : "Enable \(node.displayTitle)")
                        .help(node.enabled ? "Bypass node (B)" : "Enable node (B)")
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(node.parameterSummary(availableStyleTitles: styleTitles))
                        .font(.system(size: 11))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let itemCount {
                        Text("\(itemCount) \(itemCount == 1 ? "item" : "items")")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(LuttyTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(LuttyTheme.accent.opacity(0.14)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, ports.count > 1 ? 88 : 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(width: width, height: height, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(LuttyTheme.inspector)
                    .overlay {
                        if !node.enabled {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(LuttyTheme.divider, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        } else if isSelected {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                        } else if isVisited {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(Color.green.opacity(0.75), lineWidth: 1.6)
                        } else {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                        }
                    }
                    .shadow(color: isVisited ? Color.green.opacity(0.22) : Color.black.opacity(0.32), radius: isVisited ? 8 : 4)
            }
            .opacity(node.enabled ? 1.0 : 0.56)
            .contentShape(RoundedRectangle(cornerRadius: 9))
            .onTapGesture(count: 2) {
                setSelectedNodeID(node.id)
                automation.showMiniPreview = true
                workspace.inspectWorkflowNodePreview(nodeID: node.id)
            }
            .onTapGesture(count: 1) {
                setSelectedNodeID(node.id)
            }
            .gesture(nodeDragGesture(for: node))
            .luttyContextMenu(
                isEnabled: isEditable && !node.isInput,
                onOpen: {
                    setSelectedNodeID(node.id)
                },
                makeMenu: {
                    let menu = LuttyNativeMenu.menu(title: node.displayTitle)
                    LuttyNativeMenu.addItem(
                        to: menu,
                        title: node.enabled ? "Bypass Node (B)" : "Enable Node (B)",
                        symbol: node.enabled ? "pause.circle" : "power.circle"
                    ) {
                        automation.toggleGraphNodeEnabled(node.id)
                    }
                    LuttyNativeMenu.addItem(to: menu, title: "Duplicate Node (⌘D)", symbol: "plus.square.on.square") {
                        automation.duplicateGraphNode(node.id)
                    }
                    LuttyNativeMenu.addItem(to: menu, title: "Tidy Layout", symbol: "rectangle.3.group") {
                        automation.tidyGraphLayout()
                        fitGraph()
                    }
                    LuttyNativeMenu.addSeparator(to: menu)
                    LuttyNativeMenu.addItem(to: menu, title: "Delete Node (⌫)", symbol: "trash") {
                        automation.deleteGraphNode(node.id, healConnections: true)
                    }
                    return menu
                }
            )

            // Input port dot (left center, except `.input`)
            if !node.isInput {
                let inputY = height / 2.0
                Circle()
                    .fill(isDropTarget ? LuttyTheme.accent : LuttyTheme.raised)
                    .overlay {
                        Circle().strokeBorder(isDropTarget ? Color.white : LuttyTheme.secondary, lineWidth: isDropTarget ? 2 : 1.4)
                    }
                    .frame(width: isDropTarget ? 15 : 11, height: isDropTarget ? 15 : 11)
                    .position(x: 0, y: inputY)
                    .allowsHitTesting(false)
            }

            // Output port dots (right side, strictly centered on `WorkflowCanvasGeometry.outputPortPosition`)
            ForEach(ports, id: \.self) { port in
                let portPos = WorkflowCanvasGeometry.outputPortPosition(for: node, port: port)
                let localY = CGFloat(portPos.y - node.position.y)
                let tint = portColor(port)
                let label = outputPortLabel(port, on: node)

                if ports.count > 1 {
                    Text(label)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tint)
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
                    .gesture(wireDragGesture(from: node.id, port: port))
                    .accessibilityLabel("\(node.displayTitle) \(label) output port")
            }
        }
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Node: \(node.displayTitle), \(preflight.displayTitle)")
    }

    private func nodeDragGesture(for node: WorkflowNode) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.canvasSpace))
            .onChanged { value in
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
            .onEnded { value in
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
    }

    private func wireDragGesture(from sourceNodeID: UUID, port: WorkflowPort) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.canvasSpace))
            .onChanged { value in
                guard isEditable else { return }
                state.activeWireFrom = (sourceNodeID, port)
                state.activeWireCursorScreen = value.location
                state.hoveredTargetNodeID = findDropInputNode(nearScreen: value.location, excluding: sourceNodeID)
            }
            .onEnded { value in
                guard isEditable, let from = state.activeWireFrom else { return }
                let targetID = findDropInputNode(nearScreen: value.location, excluding: from.nodeID)
                state.activeWireFrom = nil
                state.activeWireCursorScreen = nil
                state.hoveredTargetNodeID = nil
                if let targetID {
                    automation.connectGraphPort(from: from.nodeID, port: from.port, to: targetID)
                }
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
            if automation.showMiniPreview, let selection = workspace.selection {
                miniPreviewCard(for: selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(12)
            }
            miniMapView(viewportSize: size, currentGraph: currentGraph, nodesByID: nodesByID)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(12)
        }
    }

    private func miniPreviewCard(for selection: URL) -> some View {
        let preview: WorkflowNodeMiniPreview? = {
            guard let p = automation.inspectedNodePreview,
                  p.source == selection,
                  p.workflowID == displayedWorkflow?.id,
                  p.nodeID == selectedNodeID else { return nil }
            return p
        }()
        let image = preview?.image ?? workspace.posters.images[selection]
        let statusText: String = if let preview {
            "\(preview.nodeTitle): \(preview.statusLabel)"
        } else {
            selectedNodeID != nil ? "Double-click node to inspect" : "Active media"
        }

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(selection.lastPathComponent)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if let nodeID = selectedNodeID {
                    Button {
                        workspace.inspectWorkflowNodePreview(nodeID: nodeID)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh node preview")
                    .help("Refresh node preview")
                }
                Button {
                    automation.showMiniPreview = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide mini preview")
                .help("Hide mini preview")
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.black.opacity(0.65))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: GradeEngine.isVideo(selection) ? "film" : "photo")
                        .font(.system(size: 20))
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                Circle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 6, height: 6)
                Text(statusText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
        }
        .padding(8)
        .frame(width: 208, height: 140)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(LuttyTheme.inspector.opacity(0.94))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(LuttyTheme.divider, lineWidth: 1) }
                .shadow(color: Color.black.opacity(0.45), radius: 8)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {}
        .gesture(DragGesture(minimumDistance: 2))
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
                    Color.green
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
            RoundedRectangle(cornerRadius: 8)
                .fill(LuttyTheme.inspector.opacity(0.9))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(LuttyTheme.divider, lineWidth: 1) }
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

    private func portColor(_ port: WorkflowPort) -> Color {
        switch port {
        case .trueBranch: return .green
        case .falseBranch: return .orange
        case .elseBranch: return .purple
        case .route(let idx):
            let palette: [Color] = [.cyan, .mint, .yellow, .pink, .indigo, .teal]
            return palette[idx % palette.count]
        case .out, .in:
            return LuttyTheme.secondary
        }
    }

    private func outputPortLabel(_ port: WorkflowPort, on node: WorkflowNode) -> String {
        switch port {
        case .out, .in: return "Out"
        case .trueBranch: return "✓ True"
        case .falseBranch: return "✕ False"
        case .elseBranch: return "Else"
        case .route(let index):
            if case .switchRoute(let cases) = node.kind, cases.indices.contains(index) {
                let trimmed = cases[index].label.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "Case \(index + 1)" : trimmed
            }
            return "Case \(index + 1)"
        }
    }

    private func edgePortShortLabel(_ port: WorkflowPort, on source: WorkflowNode) -> String? {
        switch port {
        case .out, .in: return nil
        case .trueBranch: return "True"
        case .falseBranch: return "False"
        case .elseBranch: return "Else"
        case .route(let index):
            if case .switchRoute(let cases) = source.kind, cases.indices.contains(index) {
                let trimmed = cases[index].label.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "Case \(index + 1)" : trimmed
            }
            return "Case \(index + 1)"
        }
    }

    private func nodeIcon(for kind: WorkflowNode.Kind) -> String {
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

    private func nodeTint(for kind: WorkflowNode.Kind) -> Color {
        switch kind {
        case .input: LuttyTheme.accent
        case .step: LuttyTheme.primary
        case .ifElse: .green
        case .switchRoute: .cyan
        case .filter: .orange
        case .merge: .purple
        case .exportPreset: .pink
        case .audioMatch: .teal
        case .unify: .indigo
        case .composite: .mint
        }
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
