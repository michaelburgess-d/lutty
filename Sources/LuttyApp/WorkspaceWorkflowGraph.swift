import CoreGraphics
import CoreImage
import Foundation
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject
import LuttyWorkflow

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
        case .normalizeLoudness: "Normalise Loudness"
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
        case .autoEnhance: "Tone, white balance, vibrance & loudness"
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
                throw LuttyError.message("Could not create Normalise Loudness step.")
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
        page == .automation && automation.viewMode == .graph
    }

    var isWorkflowGraphCanvasEditable: Bool {
        page == .automation && automation.viewMode == .graph && automation.canEdit && !automation.running
    }

    var activeGraphWorkflow: AutomationWorkflow? {
        page == .automation ? automation.draft : nil
    }

    /// Creates a self-contained portable `AutomationStep` snapshot from a saved `PortableEditRecipe`
    /// so exported `.json` workflows remain 100% portable (Plan 115 §2.5).
    func makeWorkflowStep(from recipe: PortableEditRecipe) throws -> AutomationStep {
        let styles = importedLayerStyles
        let prepared = try recipe.prepared(groups: recipe.groups, availableStyles: styles)
        let before = Grade()
        var after = prepared.applying(to: before, isVideo: true)
        after.layerStyles = styles
        guard let step = try AutomationStep.capture(
            before: before,
            after: after,
            title: "Apply Recipe: \(recipe.name)",
            availableStyles: styles
        ) else {
            throw LuttyError.message("“\(recipe.name)” has no non-default edits to add as a step.")
        }
        return step
    }

    /// Creates a self-contained portable `AutomationStep` snapshot from a saved `CustomAdjustmentStyle`
    /// so exported `.json` workflows remain 100% portable (Plan 115 §2.5).
    func makeWorkflowStep(from style: CustomAdjustmentStyle) throws -> AutomationStep {
        let styles = importedLayerStyles
        let before = Grade()
        var after = before
        if style.isAdjustmentsOnly {
            after.picture = style.adjustments.withoutVignette
        } else {
            let layers = makeWholeFrameLayers(for: style)
            after.styleLayers = layers
            for layer in layers {
                if let key = layer.styleKey, let cube = styles[key] {
                    after.layerStyles[key] = cube
                }
            }
        }
        guard let step = try AutomationStep.capture(
            before: before,
            after: after,
            title: "Apply Style: \(style.name)",
            availableStyles: styles
        ) else {
            throw LuttyError.message("“\(style.name)” has no non-default edits to add as a step.")
        }
        return step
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
        workflowTargets(for: automation.runScope)
    }

    /// Available scopes in the shared Workflows Run / Preview Flow picker (`UX-108`, `UX-242`, Plan 116 §2.2).
    var availableWorkflowRunScopes: [WorkflowRunScope] {
        var scopes: [WorkflowRunScope] = [.current, .selected, .picked, .shown, .unifyReel]
        if automation.draft.hasCompositeSteps {
            scopes.append(.compositeProject)
        }
        return scopes
    }

    /// Resolves the ordered target files for one `WorkflowRunScope` (`UX-108`, `UX-242`, `UXP-5`, Plan 116 §2.2).
    func workflowTargets(for scope: WorkflowRunScope) -> [URL] {
        switch scope {
        case .current:
            return selection.map { [$0] } ?? []
        case .selected:
            return LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: pictures)
        case .picked:
            return pickedMedia
        case .shown:
            return visibleMedia
        case .unifyReel:
            guard unifyLoaded else { return [] }
            var seen: Set<String> = []
            return unify.selection.filter { seen.insert($0.standardizedFileURL.path).inserted }
        case .compositeProject:
            return []
        }
    }

    /// Live display label for one `WorkflowRunScope` using `FileScopeLabel` (`UX-108`, `UX-242`, `UXP-5`, Plan 116 §2.2).
    func workflowScopeLabel(_ scope: WorkflowRunScope) -> String {
        switch scope {
        case .current:
            return FileScopeLabel.currentFile
        case .selected:
            return FileScopeLabel.selectedFiles(batchSelection.count)
        case .picked:
            return FileScopeLabel.pickedFiles(fileScopeCounts.picked)
        case .shown:
            return FileScopeLabel.shownFiles(visibleMedia.count, of: pictures.count)
        case .unifyReel:
            return "Reel"
        case .compositeProject:
            return "Composite project"
        }
    }

    /// Active background `.automation` job, if any, for in-place Workflows progress and cancellation (`UX-108`, `UX-286`).
    var activeAutomationJob: BackgroundJob? {
        jobs.entries.first { $0.kind == .automation && $0.state.isActive }
    }

    /// Cancels an in-flight workflow run (`UX-108`, `UX-286`).
    func cancelRunningWorkflow() {
        guard let job = activeAutomationJob else { return }
        jobs.cancel(job.id)
    }

    /// Canvas-scoped `S` shortcut hook for Batch 2 `WorkspaceShortcuts.swift` (`UX-240`).
    @discardableResult
    func skipSelectedWorkflowNode() -> Bool {
        guard isWorkflowGraphCanvasEditable else { return false }
        let didToggle = automation.skipSelectedWorkflowNode()
        if didToggle {
            lastCommandNotice = nil
        }
        return didToggle
    }

    /// `Esc` exit hook for Batch 2 `WorkspaceShortcuts.swift` (`UX-240`, `UXP-4`).
    @discardableResult
    func exitWorkflowGraphMode() -> Bool {
        if page == .automation, automation.viewMode == .graph {
            automation.viewMode = .list
            return true
        }
        return false
    }

    /// Formatted `UX-242` / `UX-096` Batch consequence line for a branched workflow using its latest dry-run report,
    /// e.g. `"Apply 'Sort by Shape' to 12: Portrait (7) → Reel · Landscape (5) → YouTube 4K"`.
    func batchBranchConsequenceSummary(for workflow: AutomationWorkflow? = nil) -> String? {
        guard let wf = workflow ?? automation.batchWorkflow,
              wf.hasBranchingGraph,
              let report = automation.dryRunReport,
              automation.dryRunWorkflowID == wf.id else {
            return nil
        }
        return wf.effectiveGraph.batchBranchConsequenceSummary(
            workflowName: wf.name,
            report: report,
            presetTitle: { self.exportPresetTitle(for: $0) }
        )
    }

    /// Evaluates the currently focused file's single-item route trace off the main actor so Graph mode
    /// always highlights the focused file's route consistently with `UX-241` (`UX-242` item 4).
    func evaluateFocusedFileTrace(for workflow: AutomationWorkflow, source: URL) async -> WorkflowItemTrace? {
        let context = await activeMediaContextSnapshot(for: source)
        let styles = importedLayerStyles
        return await Task.detached(priority: .userInitiated) {
            let report = try? Self.evaluateDryRunChunk(
                workflow: workflow,
                contexts: [context],
                availableStyles: styles
            )
            return report?.itemTraces.first
        }.value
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
        let evaluatedGraph = workflow.effectiveGraph
        let usesBurstGrouping = evaluatedGraph.usesBurstGrouping

        automation.beginDryRun(workflowID: workflowID, graph: evaluatedGraph, targetCount: items.count)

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
                    bestInBurstOverride: globalBurst,
                    facts: evaluatedGraph.requiredFacts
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
                    let failure = FailureText(doing: "try out the workflow", unaffected: "No file was changed.", error: error)
                    await MainActor.run { [weak self] in
                        guard let self, self.workflowDryRunToken == token else { return }
                        self.automation.setDryRunError(failure.text)
                        self.report(failure)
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
                        self.succeeded(doing: "try out the workflow")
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
        let matched = applyRoutedWorkflowSelection(paths)
        let confirmation = "Selected files (\(matched.count)) — \(label)"
        status = confirmation
        lastCommandNotice = confirmation
    }

    /// Selects the exact files routed down one branch and posts the `UX-242` confirmation
    /// (`"Selected files (7) — True branch of 'Portrait?'"`) to both `status` and `lastCommandNotice`.
    func selectRoutedWorkflowFiles(_ paths: [String], branchLabel: String, nodeTitle: String) {
        let matched = applyRoutedWorkflowSelection(paths)
        let confirmation = "Selected files (\(matched.count)) — \(branchLabel) branch of '\(nodeTitle)'"
        status = confirmation
        lastCommandNotice = confirmation
    }

    private func applyRoutedWorkflowSelection(_ paths: [String]) -> [URL] {
        let normalizedTargets = Set(paths.map { LibraryPathKey.normalizedFilePath($0) })
        let matched = pictures.filter { normalizedTargets.contains(LibraryPathKey.normalizedFilePath($0.path)) }
        batchSelection = Set(matched)
        if let first = matched.first {
            if let current = selection, batchSelection.contains(current) {
                // Keep current selection when it is already inside the routed subset.
            } else {
                select(first)
            }
        }
        return matched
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

    /// The edits of the workflow's Shot Match references, for matches solved again. Nil when none of them is known here.
    func shotMatchReferenceGrades(for workflow: AutomationWorkflow) -> (@Sendable (URL) -> Grade?)? {
        var grades: [URL: Grade] = [:]
        for path in workflow.shotMatchReferencePaths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let key = LibraryPathKey.normalizedFilePath(url.path)
            if url == selection || decisions[url] != nil || librarySlice.edits[key] != nil || media.contains(url) {
                grades[url] = resolvedGrade(for: url)
            }
        }
        guard !grades.isEmpty else { return nil }
        return { [grades] url in grades[url.standardizedFileURL] }
    }

    /// The workflow's Shot Match references whose saved edits haven't been read yet.
    func unloadedShotMatchReferences(for workflow: AutomationWorkflow) -> [URL] {
        guard saveEnabled else { return [] }
        return workflow.shotMatchReferencePaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            .filter { !loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath($0.path)) }
    }

    /// The same edits, after reading any that haven't been.
    private func loadedShotMatchReferenceGrades(for workflow: AutomationWorkflow) async -> (@Sendable (URL) -> Grade?)? {
        let unloaded = unloadedShotMatchReferences(for: workflow)
        if !unloaded.isEmpty { await loadLibrarySlice(forFiles: unloaded) }
        return shotMatchReferenceGrades(for: workflow)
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
        let poster = hidesRawThumbnail(for: source) ? nil : posters.images[source]
        automation.inspectedNodePreview = WorkflowNodeMiniPreview(
            workflowID: workflowID,
            nodeID: nodeID,
            nodeTitle: nodeTitle,
            source: source,
            image: poster,
            statusLabel: isInputNode ? "Input" : "Evaluating…",
            detail: source.itemName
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
                    detail: source.itemName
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
                let referenceGrade = await self?.loadedShotMatchReferenceGrades(for: workflow)
                let result = try await prepared.applyGraph(
                    to: context,
                    sourceDuration: context.metadata?.duration,
                    exactSourceDuration: nil,
                    enhanceDeclined: declines,
                    referenceGrade: referenceGrade,
                    stopAfterNodeID: nodeID
                )
                if Task.isCancelled { return }

                let reached = result.trace.visitedNodeIDs.contains(nodeID)
                var (statusLabel, detail) = Self.describeNodeTrace(
                    nodeID: nodeID,
                    in: result.trace,
                    filteredOut: result.filteredOut
                )
                if reached, let warning = result.warnings.first {
                    (statusLabel, detail) = ("Recorded Match Used", warning)
                }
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
                        detail: FailureText.plainReason(for: error)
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
            return ("Skipped", "Skipped non-destructively.")
        }
        if nodeTrace.filteredOut {
            return ("Filtered Out", nodeTrace.evaluation?.summary)
        }
        if let target = nodeTrace.exportTarget {
            return ("Export: \(target.presetID)", nil)
        }
        if let skipped = nodeTrace.skippedReason {
            return ("Skipped", FailureText.plain(skipped))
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
                let name = nodeTrace.evaluation?.observedValue ?? "Route \(idx + 1)"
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
            Button("History", action: workspace.openHistory)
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
