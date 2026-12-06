import CoreGraphics
import CoreImage
import Foundation
import LuttyCore
import SwiftUI

enum WorkflowQuickStepPreset: String, CaseIterable, Identifiable, Sendable {
    case autoEnhance
    case lowLightDenoise
    case portraitCrop
    case landscapeCrop
    case normalizeLoudness
    case voiceIsolation
    case findMoments

    var id: Self { self }

    var title: String {
        switch self {
        case .autoEnhance: "Auto Enhance"
        case .lowLightDenoise: "Low-Light Denoise"
        case .portraitCrop: "Portrait 9:16 Crop"
        case .landscapeCrop: "Landscape 16:9 Crop"
        case .normalizeLoudness: "Normalize Loudness"
        case .voiceIsolation: "Voice Isolation"
        case .findMoments: "Find Moments"
        }
    }

    var symbol: String {
        switch self {
        case .autoEnhance: "wand.and.stars"
        case .lowLightDenoise: "sparkles"
        case .portraitCrop: "rectangle.portrait"
        case .landscapeCrop: "rectangle"
        case .normalizeLoudness: "waveform.badge.magnifyingglass"
        case .voiceIsolation: "mic"
        case .findMoments: "star.circle"
        }
    }

    var subtitle: String {
        switch self {
        case .autoEnhance: "Color & audio enhance"
        case .lowLightDenoise: "Noise reduction 45%"
        case .portraitCrop: "9:16 Auto Frame"
        case .landscapeCrop: "16:9 Auto Frame"
        case .normalizeLoudness: "Social −14 LUFS"
        case .voiceIsolation: "Isolate speech track"
        case .findMoments: "Detect video moments"
        }
    }

    func makeStep() throws -> AutomationStep {
        switch self {
        case .autoEnhance:
            return try AutomationStep.enhanceStep(title: title, steps: EnhanceStep.defaultSteps)
        case .lowLightDenoise:
            var after = Grade()
            after.picture.noiseReduction = 0.45
            guard let step = try AutomationStep.capture(before: Grade(), after: after, title: title) else {
                throw LuttyError.message("Could not create Low-Light Denoise step.")
            }
            return step
        case .portraitCrop:
            return try AutomationStep.autoFrameStep(title: title, aspect: .vertical, mode: "auto")
        case .landscapeCrop:
            return try AutomationStep.autoFrameStep(title: title, aspect: .wide, mode: "auto")
        case .normalizeLoudness:
            var after = Grade()
            after.audio.normalizeLoudness = true
            after.audio.loudnessTarget = .social
            guard let step = try AutomationStep.capture(before: Grade(), after: after, title: title) else {
                throw LuttyError.message("Could not create Normalize Loudness step.")
            }
            return step
        case .voiceIsolation:
            var after = Grade()
            after.audio.voiceMode = .isolate
            guard let step = try AutomationStep.capture(before: Grade(), after: after, title: title) else {
                throw LuttyError.message("Could not create Voice Isolation step.")
            }
            return step
        case .findMoments:
            return try AutomationStep.findMomentsStep(title: title, force: false)
        }
    }
}

@MainActor
extension Workspace {
    var isWorkflowGraphCanvasActive: Bool {
        (page == .automation && automation.viewMode == .graph)
            || (page == .batch && batchApplyKind == .workflow && automation.batchViewMode == .graph)
    }

    var isWorkflowGraphCanvasEditable: Bool {
        page == .automation && automation.viewMode == .graph && automation.canEdit && !automation.running
    }

    var activeGraphWorkflow: AutomationWorkflow? {
        switch page {
        case .automation: automation.draft
        case .batch: automation.batchWorkflow
        default: nil
        }
    }

    var workflowStyleTitles: [String: String] {
        var pairs: [(String, String)] = []
        let allStyles = stockStyles + looks
        pairs.reserveCapacity(allStyles.count * 3)
        for cube in allStyles {
            if let token = styleToken(cube), !token.isEmpty {
                pairs.append((token, cube.title))
            }
            if let raw = cube.stockLook?.rawValue, !raw.isEmpty {
                pairs.append((raw, cube.title))
            }
            if !cube.title.isEmpty {
                pairs.append((cube.title, cube.title))
            }
        }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }

    var workflowDryRunTargets: [URL] {
        if !batchSelection.isEmpty {
            return LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        }
        if !visibleMedia.isEmpty {
            return visibleMedia
        }
        if let selection {
            return [selection]
        }
        return []
    }

    func runWorkflowDryRun() {
        workflowDryRunTask?.cancel()
        workflowDryRunTask = nil
        workflowDryRunToken += 1
        let token = workflowDryRunToken

        guard let workflow = activeGraphWorkflow else {
            automation.finishDryRun(workflowID: UUID(), report: nil)
            return
        }
        let targets = workflowDryRunTargets
        guard !targets.isEmpty else {
            automation.finishDryRun(workflowID: workflow.id, report: nil)
            status = "Select or open media files to preview workflow routing."
            return
        }

        let items = targets.map {
            (url: $0, grade: resolvedGrade(for: $0), moments: clipMoments(for: $0), mark: self.workflow.mark(for: $0))
        }
        let savedPlaceNames = placeNames.savedNames
        let styles = importedLayerStyles
        let workflowID = workflow.id
        let usesBurstGrouping = workflow.effectiveGraph.usesBurstGrouping

        automation.beginDryRun(workflowID: workflowID, targetCount: items.count)

        workflowDryRunTask = Task.detached(priority: .userInitiated) { [weak self] in
            let chunkSize = 64
            let globalBurst: [URL: Bool]? = usesBurstGrouping
                ? WorkflowMediaContext.cachedBestInBurst(for: items)
                : nil
            var accumulatedReport = WorkflowDryRunReport.empty

            for start in stride(from: 0, to: items.count, by: chunkSize) {
                if Task.isCancelled { return }
                let end = min(start + chunkSize, items.count)
                let slice = Array(items[start..<end])
                let inspected = await WorkflowMediaContext.inspectBatch(
                    slice,
                    savedPlaceNames: savedPlaceNames,
                    namedLibraryFilters: [:],
                    includeBurstGrouping: false,
                    bestInBurstOverride: globalBurst
                )
                if Task.isCancelled { return }

                var chunkContexts: [WorkflowMediaContext] = []
                chunkContexts.reserveCapacity(slice.count)
                for entry in slice {
                    let context = inspected[entry.url] ?? WorkflowMediaContext(
                        url: entry.url,
                        grade: entry.grade,
                        moments: entry.moments,
                        mark: entry.mark,
                        isBestInBurst: globalBurst?[entry.url],
                        namedLibraryFilters: [:]
                    )
                    chunkContexts.append(context)
                }

                let chunkReport: WorkflowDryRunReport
                do {
                    chunkReport = try Self.evaluateDryRunChunk(
                        workflow: workflow,
                        contexts: chunkContexts,
                        availableStyles: styles
                    )
                } catch {
                    if Task.isCancelled { return }
                    let message = error.localizedDescription
                    await MainActor.run { [weak self] in
                        guard let self, self.workflowDryRunToken == token else { return }
                        self.automation.setDryRunError(message)
                        self.status = message
                    }
                    return
                }

                accumulatedReport = accumulatedReport.merging(chunkReport)
                let snapshot = accumulatedReport
                let isFinal = end >= items.count

                await MainActor.run { [weak self] in
                    guard let self, self.workflowDryRunToken == token else { return }
                    if isFinal {
                        self.automation.finishDryRun(workflowID: workflowID, report: snapshot)
                    } else {
                        self.automation.updateDryRunProgress(workflowID: workflowID, report: snapshot)
                    }
                }
            }
        }
    }

    private nonisolated static func evaluateDryRunChunk(
        workflow: AutomationWorkflow,
        contexts: [WorkflowMediaContext],
        availableStyles: [String: Cube]
    ) throws -> WorkflowDryRunReport {
        let graph = workflow.effectiveGraph
        if !graph.nodes.contains(where: { !$0.isInput }) {
            let inputID = graph.inputNode?.id
            let counts: [UUID: Int] = inputID.map { [$0: contexts.count] } ?? [:]
            let traces = contexts.map { ctx in
                WorkflowItemTrace(
                    file: ctx.url.path,
                    visitedNodeIDs: inputID.map { [$0] } ?? [],
                    traversedEdgeIDs: []
                )
            }
            return WorkflowDryRunReport(
                totalItems: contexts.count,
                completedItems: contexts.count,
                filteredOutItems: 0,
                failedItems: 0,
                nodeCounts: counts,
                edgeCounts: [:],
                portCounts: [:],
                portItems: [:],
                itemTraces: traces
            )
        }
        return try WorkflowGraphEvaluator.dryRun(
            workflow: workflow,
            items: contexts,
            availableStyles: availableStyles
        )
    }

    func selectRoutedWorkflowFiles(_ paths: [String], label: String) {
        let normalizedTargets = Set(paths.map { LibraryPathKey.normalizedFilePath($0) })
        let matched = media.filter { normalizedTargets.contains(LibraryPathKey.normalizedFilePath($0.path)) }
        batchSelection = Set(matched)
        if let first = matched.first {
            if let current = selection, batchSelection.contains(current) {
                // Keep current selection when it is already inside the routed subset.
            } else {
                select(first)
            }
        }
        status = "Selected \(matched.count) \(matched.count == 1 ? "file" : "files") routed through \(label)."
    }

    func openBatchWorkflowInGraphEditor(selectingNodeID: UUID? = nil) {
        guard let batchID = automation.batchWorkflowID else { return }
        if automation.draft.id == batchID {
            automation.viewMode = .graph
            automation.selectedNodeID = selectingNodeID
            automation.selectedEdgeID = nil
            page = .automation
            return
        }
        if automation.running {
            status = "Wait for the running workflow to finish before editing another workflow."
            return
        }
        if !automation.canEdit {
            status = "Pause workflow recording or wait for saving to finish before editing another workflow."
            return
        }
        if automation.unsaved {
            status = "Save or revert your open workflow draft before editing another workflow."
            return
        }
        automation.select(batchID)
        automation.viewMode = .graph
        automation.selectedNodeID = selectingNodeID
        automation.selectedEdgeID = nil
        page = .automation
    }

    func inspectWorkflowNodePreview(nodeID: UUID) {
        workflowNodePreviewTask?.cancel()
        workflowNodePreviewTask = nil
        workflowNodePreviewToken += 1
        let token = workflowNodePreviewToken

        guard let source = selection, let workflow = activeGraphWorkflow else {
            automation.inspectedNodePreview = nil
            return
        }

        let workflowID = workflow.id
        let targetNode = workflow.effectiveGraph.node(id: nodeID)
        let nodeTitle = targetNode?.displayTitle ?? "Node"
        let isInputNode = targetNode?.isInput ?? false
        let poster = posters.images[source]
        automation.inspectedNodePreview = WorkflowNodeMiniPreview(
            workflowID: workflowID,
            nodeID: nodeID,
            nodeTitle: nodeTitle,
            source: source,
            image: poster,
            statusLabel: isInputNode ? "Input" : "Evaluating…",
            detail: source.lastPathComponent
        )

        let baseGrade = resolvedGrade(for: source)
        let baseMoments = clipMoments(for: source)
        let mark = self.workflow.mark(for: source)
        let declines = enhanceDeclined(for: source)
        let savedPlaceNames = placeNames.savedNames
        let styles = importedLayerStyles
        let isVideo = GradeEngine.isVideo(source)

        workflowNodePreviewTask = Task.detached(priority: .userInitiated) { [weak self] in
            if isInputNode {
                let preview = WorkflowNodeMiniPreview(
                    workflowID: workflowID,
                    nodeID: nodeID,
                    nodeTitle: nodeTitle,
                    source: source,
                    image: poster,
                    statusLabel: "Input",
                    detail: source.lastPathComponent
                )
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self, self.workflowNodePreviewToken == token, self.selection == source else { return }
                    self.automation.inspectedNodePreview = preview
                }
                return
            }

            let context = await WorkflowMediaContext.inspect(
                source,
                grade: baseGrade,
                moments: baseMoments,
                mark: mark,
                savedPlaceNames: savedPlaceNames,
                namedLibraryFilters: [:]
            )
            if Task.isCancelled { return }

            let preview: WorkflowNodeMiniPreview
            do {
                let prepared = try workflow.prepared(availableStyles: styles)
                let result = try await prepared.applyGraph(
                    to: context,
                    sourceDuration: context.metadata?.duration,
                    exactSourceDuration: nil,
                    enhanceDeclined: declines,
                    referenceGrade: nil,
                    stopAfterNodeID: nodeID
                )
                if Task.isCancelled { return }

                let reached = result.trace.visitedNodeIDs.contains(nodeID)
                let (statusLabel, detail) = Self.describeNodeTrace(
                    nodeID: nodeID,
                    in: result.trace,
                    filteredOut: result.filteredOut
                )
                let effectiveGrade = (!reached || result.filteredOut) ? baseGrade : result.grade
                let changed = reached && !result.filteredOut && result.trace.nodeTraces.contains(where: \.appliedGradeChange)
                let renderedThumb = Self.renderMiniPreviewImage(
                    source: source,
                    isVideo: isVideo,
                    fallbackPoster: poster,
                    originalGrade: baseGrade,
                    resultGrade: effectiveGrade,
                    changed: changed
                )
                preview = WorkflowNodeMiniPreview(
                    workflowID: workflowID,
                    nodeID: nodeID,
                    nodeTitle: nodeTitle,
                    source: source,
                    image: renderedThumb ?? poster,
                    statusLabel: statusLabel,
                    detail: detail
                )
            } catch {
                // Fall back to lightweight dry-run trace when live prepare/apply cannot run (e.g. incomplete draft).
                let report = try? Self.evaluateDryRunChunk(
                    workflow: workflow,
                    contexts: [context],
                    availableStyles: styles
                )
                if let trace = report?.itemTraces.first {
                    let (statusLabel, detail) = Self.describeNodeTrace(
                        nodeID: nodeID,
                        in: trace,
                        filteredOut: trace.droppedByFilterNodeID != nil
                    )
                    preview = WorkflowNodeMiniPreview(
                        workflowID: workflowID,
                        nodeID: nodeID,
                        nodeTitle: nodeTitle,
                        source: source,
                        image: poster,
                        statusLabel: statusLabel,
                        detail: detail
                    )
                } else {
                    preview = WorkflowNodeMiniPreview(
                        workflowID: workflowID,
                        nodeID: nodeID,
                        nodeTitle: nodeTitle,
                        source: source,
                        image: poster,
                        statusLabel: "Unavailable",
                        detail: error.localizedDescription
                    )
                }
            }

            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self, self.workflowNodePreviewToken == token, self.selection == source else { return }
                self.automation.inspectedNodePreview = preview
            }
        }
    }

    private nonisolated static func describeNodeTrace(
        nodeID: UUID,
        in trace: WorkflowItemTrace,
        filteredOut: Bool
    ) -> (label: String, detail: String?) {
        guard let nodeTrace = trace.nodeTraces.first(where: { $0.nodeID == nodeID }) else {
            return ("Not Reached", filteredOut ? "Stopped earlier by a filter." : "Not on active branch.")
        }
        if nodeTrace.bypassed {
            return ("Bypassed", "Skipped non-destructively.")
        }
        if nodeTrace.filteredOut {
            return ("Filtered Out", nodeTrace.evaluation?.summary)
        }
        if let target = nodeTrace.exportTarget {
            return ("Export: \(target.presetID)", nil)
        }
        if let skipped = nodeTrace.skippedReason {
            return ("Skipped", skipped)
        }
        if let port = nodeTrace.chosenPort {
            switch port {
            case .trueBranch:
                return ("Matched True", nodeTrace.evaluation?.summary)
            case .falseBranch:
                return ("Matched False", nodeTrace.evaluation?.summary)
            case .elseBranch:
                return ("Routed Else", nodeTrace.evaluation?.summary)
            case .route(let idx):
                let name = nodeTrace.evaluation?.observedValue ?? "Case \(idx + 1)"
                return ("Matched \(name)", nodeTrace.evaluation?.summary)
            case .out, .in:
                break
            }
        }
        if nodeTrace.appliedGradeChange {
            return ("Step Applied", nil)
        }
        if nodeTrace.nodeKind == "input" {
            return ("Input", nil)
        }
        return ("Visited", nodeTrace.evaluation?.summary)
    }

    private nonisolated static func renderMiniPreviewImage(
        source: URL,
        isVideo: Bool,
        fallbackPoster: CGImage?,
        originalGrade: Grade,
        resultGrade: Grade,
        changed: Bool
    ) -> CGImage? {
        guard changed else { return fallbackPoster }
        let engine = GradeEngine()
        let baseCI: CIImage
        if !isVideo,
           let opened = try? engine.openStill(source, preview: true, lensCorrection: resultGrade.geometry.rawLensCorrection, input: resultGrade.input) {
            baseCI = opened
        } else if let fallbackPoster {
            baseCI = CIImage(cgImage: fallbackPoster)
        } else {
            return fallbackPoster
        }
        let extent = baseCI.extent
        let longEdge = max(extent.width, extent.height)
        guard longEdge.isFinite, longEdge > 0 else { return fallbackPoster }
        let scale = min(1.0, 280.0 / longEdge)
        let scaled = scale < 0.99
            ? baseCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : baseCI
        let rendered = engine.render(scaled, with: resultGrade, includeText: true, sourceScale: scale)
        guard !rendered.extent.isNull, !rendered.extent.isEmpty else { return fallbackPoster }
        return engine.context.createCGImage(rendered, from: rendered.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            ?? fallbackPoster
    }

    func activeMediaContextSnapshot(for url: URL) async -> WorkflowMediaContext {
        let baseGrade = resolvedGrade(for: url)
        let baseMoments = clipMoments(for: url)
        let mark = workflow.mark(for: url)
        let savedPlaceNames = placeNames.savedNames
        return await Task.detached(priority: .userInitiated) {
            await WorkflowMediaContext.inspect(
                url,
                grade: baseGrade,
                moments: baseMoments,
                mark: mark,
                savedPlaceNames: savedPlaceNames,
                namedLibraryFilters: [:]
            )
        }.value
    }
}

/// Routes Edit menu Undo/Redo to the workflow graph undo stack when Workflows › Graph is active,
/// delegating all other tabs to `CompositeAwareHistoryMenuCommands`.
struct WorkflowAwareHistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.historyDocument == .workflowGraph {
            WorkflowGraphHistoryMenuItems(automation: workspace.automation)
            Button("Edit History", action: workspace.openHistory)
        } else {
            CompositeAwareHistoryMenuCommands(workspace: workspace)
        }
    }
}

private struct WorkflowGraphHistoryMenuItems: View {
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        Button(automation.undoGraphTitle ?? "Undo Graph Change", action: automation.undoGraph)
            .disabled(!automation.canUndoGraph)
        Button(automation.redoGraphTitle ?? "Redo Graph Change", action: automation.redoGraph)
            .disabled(!automation.canRedoGraph)
    }
}
