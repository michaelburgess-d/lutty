import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI

enum WorkflowViewMode: String, CaseIterable, Sendable {
    case list
    case graph

    var title: String {
        switch self {
        case .list: "List"
        case .graph: "Graph"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .graph: "point.3.connected.trianglepath.dotted"
        }
    }
}

struct WorkflowNodeMiniPreview: @unchecked Sendable {
    let nodeID: UUID
    let source: URL
    let image: CGImage?
    let statusLabel: String
    let detail: String?
}

enum EnhanceRecording: Sendable {
    case run([EnhanceStep], AudioEdits.LoudnessTarget)
    case toggle(EnhanceStep, enabled: Bool)
}

@MainActor
final class AutomationWorkspace: ObservableObject {
    private struct Capture: Sendable {
        let before: Grade
        var after: Grade
        let title: String
        let mergeKey: String?
        let resetCuts: Bool
        var autoFrameMode: AutoFrameMode? = nil
        /// Set when the edit was Auto Style Controls, so the step measures each target again.
        var styleAutoMethod: StyleAutoMethod? = nil
        var styleAutoControls: Set<StyleAutoControl> = []
        var moments: (before: ClipMoments, after: ClipMoments)?
        var momentsAction: AutomationWorkflow.MomentsAction? = nil
        var enhance: EnhanceRecording?
    }

    @Published private(set) var saved: [AutomationWorkflow] = []
    @Published private(set) var draft = AutomationWorkflow(name: "Untitled Workflow")
    @Published private(set) var recordingAsset: URL?
    /// Changes on the Unify tab are being recorded as Unify steps.
    @Published private(set) var recordingUnify = false
    /// Changes on Record › Composite are being recorded as Composite steps.
    @Published private(set) var recordingComposite = false
    @Published private(set) var processingSteps = false
    @Published private(set) var unsaved = false
    @Published private(set) var message: String?
    @Published private(set) var running = false
    @Published private(set) var saving = false
    @Published private(set) var report: [AutomationRunItem] = []
    @Published private(set) var loaded = false
    @Published private(set) var canWriteLibrary = true
    @Published private(set) var libraryLoadError: String?
    @Published var batchWorkflowID: UUID? {
        didSet {
            if oldValue != batchWorkflowID {
                report = []
                message = nil
                selectedBatchNodeID = nil
                if dryRunWorkflowID != batchWorkflowID {
                    dryRunReport = nil
                    dryRunWorkflowID = nil
                    dryRunTargetCount = 0
                    dryRunRunning = false
                }
            }
        }
    }
    @Published var viewMode: WorkflowViewMode = .list
    @Published var batchViewMode: WorkflowViewMode = .list
    @Published var selectedNodeID: UUID?
    @Published var selectedBatchNodeID: UUID?
    @Published var showMiniPreview: Bool = true
    @Published private(set) var dryRunReport: WorkflowDryRunReport?
    @Published private(set) var dryRunWorkflowID: UUID?
    @Published private(set) var dryRunTargetCount: Int = 0
    @Published private(set) var dryRunRunning: Bool = false
    @Published private(set) var graphError: String?
    @Published private(set) var graphUndo = WorkflowGraphUndoStack()
    @Published var inspectedNodePreview: WorkflowNodeMiniPreview?

    var canUndoGraph: Bool { canEdit && !running && graphUndo.canUndo }
    var canRedoGraph: Bool { canEdit && !running && graphUndo.canRedo }
    var undoGraphTitle: String? { graphUndo.undoLabel.map { "Undo \($0)" } }
    var redoGraphTitle: String? { graphUndo.redoLabel.map { "Redo \($0)" } }

    private let library: URL
    private var loading = false
    private var pending: Capture?
    private var pendingTimer: Task<Void, Never>?
    private var queued: [Capture] = []
    private var worker: Task<Void, Never>?
    private var insertAt = 0
    private var amendableEnhanceID: UUID?
    private struct UnifyCapture {
        let before: UnifyCommit
        var after: UnifyCommit
        let title: String
        let mergeKey: String?
    }
    private var pendingUnify: UnifyCapture?
    private var unifyTimer: Task<Void, Never>?
    private var unifyInsertAt = 0
    private var compositeInsertAt = 0

    init(library: URL = URL.applicationSupportDirectory.appending(path: "Lutty/Automations/workflows.json")) {
        self.library = library
    }

    var canEdit: Bool { loaded && recordingAsset == nil && !recordingUnify && !recordingComposite && !processingSteps && !saving }
    var batchWorkflow: AutomationWorkflow? { saved.first { $0.id == batchWorkflowID } }

    func load() async {
        guard !loaded, !loading else { return }
        loading = true
        defer {
            loading = false
            loaded = true
        }
        let url = library
        do {
            saved = try await Task.detached(priority: .utility) {
                guard FileManager.default.fileExists(atPath: url.path) else { return [] }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let limit = 32 * 1024 * 1024
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw LuttyError.message("The workflow library is too large.") }
                let workflows = try JSONDecoder().decode([AutomationWorkflow].self, from: data)
                try workflows.forEach { try $0.validate() }
                guard Set(workflows.map(\.id)).count == workflows.count else {
                    throw LuttyError.message("The workflow library has duplicate identifiers.")
                }
                return workflows
            }.value
        } catch {
            canWriteLibrary = false
            libraryLoadError = "Could not read the workflow library. " + error.localizedDescription
            message = libraryLoadError
        }
    }

    func select(_ id: UUID?) {
        guard canEdit, !unsaved else { return }
        if let id {
            guard let workflow = saved.first(where: { $0.id == id }) else { return }
            draft = workflow
            LuttySectionRegistry.open("workflows.workflow")
        } else {
            draft = AutomationWorkflow(name: "Untitled Workflow")
        }
        report = []
        message = nil
        resetGraphSessionState(clearDryRun: true)
    }

    func rename(_ title: String) {
        guard canEdit, title != draft.name else { return }
        draft.name = title
        unsaved = true
    }

    func begin(on asset: URL, at index: Int? = nil) {
        guard canEdit, !running else { return }
        insertAt = min(draft.steps.count, max(0, index ?? draft.steps.count))
        amendableEnhanceID = nil
        recordingAsset = asset
        report = []
        message = nil
        LuttySectionRegistry.open("workflows.workflow")
    }

    func pause() {
        var wasRecording = false
        if recordingUnify {
            wasRecording = true
            recordingUnify = false
            flushUnify()
        }
        if recordingComposite {
            wasRecording = true
            recordingComposite = false
        }
        if recordingAsset != nil {
            wasRecording = true
            recordingAsset = nil
            flushPending()
        }
        if wasRecording { LuttySectionRegistry.open("workflows.workflow") }
    }

    /// Record committed Composite layout, audio, output, and title card changes as Composite steps.
    func beginComposite(at index: Int? = nil) {
        guard canEdit, !running else { return }
        compositeInsertAt = min(draft.composite.count, max(0, index ?? draft.composite.count))
        recordingComposite = true
        report = []
        message = nil
    }

    /// Records a committed Composite step while Composite or workflow recording is active.
    func captureComposite(_ step: AutomationCompositeStep) {
        guard recordingComposite || recordingAsset != nil else { return }
        guard draft.stepCount < AutomationWorkflow.stepLimit else {
            message = "This workflow has reached its step limit."
            recordingComposite = false
            return
        }
        do {
            try step.validate()
        } catch {
            message = error.localizedDescription
            return
        }
        let at = recordingComposite ? min(compositeInsertAt, draft.composite.count) : draft.composite.count
        draft.composite.insert(step, at: at)
        if recordingComposite { compositeInsertAt = at + 1 }
        syncLinearGraphIfPresent()
        unsaved = true
    }

    /// Record changes to the Unify reel's media, order, style and options as Unify steps, inserted at `index`
    /// among the Unify steps (at the end by default).
    func beginUnify(at index: Int? = nil) {
        guard canEdit, !running else { return }
        unifyInsertAt = min(draft.unify.count, max(0, index ?? draft.unify.count))
        recordingUnify = true
        report = []
        message = nil
        LuttySectionRegistry.open("workflows.workflow")
    }

    /// Queues a recorded Unify change. Changes with the same `mergeKey` in quick succession, such as a slider drag,
    /// become one step.
    func captureUnify(before: UnifyCommit, after: UnifyCommit, title: String, mergeKey: String?) {
        guard recordingUnify else { return }
        if let mergeKey, pendingUnify?.mergeKey == mergeKey {
            pendingUnify?.after = after
        } else {
            flushUnify()
            pendingUnify = UnifyCapture(before: before, after: after, title: title, mergeKey: mergeKey)
        }
        unifyTimer?.cancel()
        unifyTimer = nil
        if mergeKey == nil {
            flushUnify()
        } else {
            unifyTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
                self?.flushUnify()
            }
        }
    }

    private func flushUnify() {
        unifyTimer?.cancel()
        unifyTimer = nil
        guard let capture = pendingUnify else { return }
        pendingUnify = nil
        let steps = AutomationUnifyStep.capture(before: capture.before, after: capture.after, title: capture.title)
        guard !steps.isEmpty else { return }
        guard draft.stepCount + steps.count <= AutomationWorkflow.stepLimit else {
            showStatus("This workflow has reached its step limit.")
            recordingUnify = false
            return
        }
        let at = min(unifyInsertAt, draft.unify.count)
        draft.unify.insert(contentsOf: steps, at: at)
        unifyInsertAt = at + steps.count
        syncLinearGraphIfPresent()
        unsaved = true
        LuttySectionRegistry.open("workflows.workflow")
    }

    /// Records an automatic Moments step (version 12) such as Find Moments or Keep Only Moments.
    func captureMomentsAction(asset: URL, action: AutomationWorkflow.MomentsAction, title: String) {
        guard recordingAsset == asset else { return }
        flushPending()
        pending = Capture(before: Grade(), after: Grade(), title: title, mergeKey: nil, resetCuts: false,
                          momentsAction: action)
        flushPending()
    }

    /// Queues a recorded edit. With `autoFrameMode`, the step reruns Auto Frame on each target instead of
    /// copying this asset's crop and geometry.
    /// With `holdsOpen`, the change belongs to a gesture still in progress: it merges with the pending step and no
    /// inactivity timer runs, so the step is written when the gesture ends (`sliderEditing(false)`).
    func capture(asset: URL, before: Grade, after: Grade, title: String, mergeKey: String?, holdsOpen: Bool = false,
                 resetCuts: Bool = false,
                 autoFrameMode: AutoFrameMode? = nil,
                 styleAuto: (method: StyleAutoMethod, controls: Set<StyleAutoControl>)? = nil,
                 moments: (before: ClipMoments, after: ClipMoments)? = nil,
                 enhance: EnhanceRecording? = nil) {
        guard recordingAsset == asset else { return }
        let reruns = autoFrameMode != nil || styleAuto != nil || enhance != nil
        let mergeKey = moments == nil ? mergeKey : nil
        if !reruns, let mergeKey, pending?.mergeKey == mergeKey {
            pending?.after = after
        } else {
            flushPending()
            pending = Capture(before: before, after: after, title: title, mergeKey: reruns ? nil : mergeKey,
                              resetCuts: resetCuts, autoFrameMode: autoFrameMode,
                              styleAutoMethod: styleAuto?.method, styleAutoControls: styleAuto?.controls ?? [],
                              moments: moments, enhance: enhance)
        }
        if mergeKey == nil {
            flushPending()
        } else if holdsOpen {
            pendingTimer?.cancel()
            pendingTimer = nil
        } else {
            pendingTimer?.cancel()
            pendingTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
                self?.flushPending()
            }
        }
    }

    func finishGesture() {
        flushPending()
        flushUnify()
    }

    func sliderEditing(_ editing: Bool) {
        if !editing { finishGesture() }
    }

    private func amendEnhance(_ step: EnhanceStep, enabled: Bool) throws -> Bool {
        // Only amend an adjacent run. Intervening edits must keep their recorded order.
        let index = insertAt - 1
        guard draft.steps.indices.contains(index), draft.steps[index].id == amendableEnhanceID,
              let run = draft.steps[index].enhance else { return false }
        var requested = Set(run.steps)
        if enabled { requested.insert(step) } else { requested.remove(step) }
        if requested.isEmpty {
            draft.steps.remove(at: index)
            insertAt -= 1
            amendableEnhanceID = nil
        } else {
            let original = draft.steps[index]
            draft.steps[index] = try AutomationStep.enhanceStep(id: original.id, title: original.title,
                                                                 steps: EnhanceStep.allCases.filter(requested.contains),
                                                                 automaticLoudnessTarget: run.automaticLoudnessTarget)
        }
        syncLinearGraphIfPresent()
        unsaved = true
        return true
    }

    private func flushPending() {
        pendingTimer?.cancel()
        pendingTimer = nil
        guard let item = pending else { return }
        pending = nil
        queued.append(item)
        guard worker == nil else { return }
        processingSteps = true
        worker = Task { [weak self] in
            guard let self else { return }
            defer {
                self.processingSteps = false
                self.worker = nil
            }
            while !self.queued.isEmpty {
                let capture = self.queued.removeFirst()
                do {
                    if case .toggle(let step, let enabled) = capture.enhance,
                       try self.amendEnhance(step, enabled: enabled) { continue }
                    guard self.draft.stepCount < AutomationWorkflow.stepLimit else {
                        throw LuttyError.message("This workflow has reached its step limit.")
                    }
                    let step = try await Task.detached(priority: .utility) { () throws -> AutomationStep? in
                        if let action = capture.momentsAction {
                            switch action {
                            case .findMoments(let force):
                                return try AutomationStep.findMomentsStep(title: capture.title, force: force)
                            case .keepOnlyMoments(let scope):
                                return try AutomationStep.keepOnlyMomentsStep(title: capture.title, scope: scope)
                            }
                        }
                        if case .run(let steps, let target) = capture.enhance {
                            return try AutomationStep.enhanceStep(title: capture.title, steps: steps,
                                                                   automaticLoudnessTarget: target)
                        }
                        if let method = capture.styleAutoMethod {
                            return try AutomationStep.autoStyleControlsStep(title: capture.title, method: method,
                                                                            controls: capture.styleAutoControls)
                        }
                        if let mode = capture.autoFrameMode {
                            let aspect = capture.after.crop
                            return try AutomationStep.autoFrameStep(
                                title: capture.title, aspect: aspect,
                                customRatio: aspect == .custom ? capture.after.effectiveCropRatio : nil, mode: mode.rawValue)
                        }
                        return try AutomationStep.capture(before: capture.before, after: capture.after, title: capture.title,
                                                          availableStyles: capture.after.layerStyles, resetCuts: capture.resetCuts,
                                                          moments: capture.moments)
                    }.value
                    if let step {
                        if self.draft.hasBranchingGraph {
                            self.appendRecordedStepToBranchingGraph(step)
                        } else {
                            let safeIndex = min(self.insertAt, self.draft.steps.count)
                            self.draft.steps.insert(step, at: safeIndex)
                            self.amendableEnhanceID = step.enhance == nil ? nil : step.id
                            self.insertAt = safeIndex + 1
                            self.syncLinearGraphIfPresent()
                            self.unsaved = true
                        }
                        LuttySectionRegistry.open("workflows.workflow")
                    }
                } catch {
                    self.showStatus(error.localizedDescription)
                    self.recordingAsset = nil
                    self.pendingTimer?.cancel()
                    self.pendingTimer = nil
                    self.pending = nil
                    self.queued.removeAll()
                }
            }
        }
    }

    /// Records an applied Batch Match Audio as one set-level step. Replaying it writes the recorded audio settings
    /// to the matching clips without measuring or solving again.
    func captureAudioMatch(transaction: BatchAudioMatch.Transaction, title: String = BatchAudioMatch.historyLabel) {
        guard recordingAsset != nil else { return }
        guard draft.stepCount < AutomationWorkflow.stepLimit else {
            showStatus("This workflow has reached its step limit.")
            return
        }
        do {
            let step = try AutomationAudioMatchStep.capture(from: transaction, title: title)
            draft.audioMatch.append(step)
            syncLinearGraphIfPresent()
            unsaved = true
            LuttySectionRegistry.open("workflows.workflow")
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    /// What a Match Audio step does when a recorded clip or a run's clip has no partner.
    func setAudioMatchPolicy(_ id: UUID, policy: AutomationAudioMatchStep.MissingTargetPolicy) {
        guard canEdit, let index = draft.audioMatch.firstIndex(where: { $0.id == id }),
              draft.audioMatch[index].missingTargetPolicy != policy else { return }
        draft.audioMatch[index].missingTargetPolicy = policy
        unsaved = true
    }

    /// Move a grade, Unify or Match Audio step within its own list.
    func move(_ id: UUID, by offset: Int) {
        guard canEdit else { return }
        if let index = draft.steps.firstIndex(where: { $0.id == id }) {
            guard draft.steps.indices.contains(index + offset) else { return }
            draft.steps.swapAt(index, index + offset)
        } else if let index = draft.unify.firstIndex(where: { $0.id == id }) {
            guard draft.unify.indices.contains(index + offset) else { return }
            draft.unify.swapAt(index, index + offset)
        } else if let index = draft.audioMatch.firstIndex(where: { $0.id == id }) {
            guard draft.audioMatch.indices.contains(index + offset) else { return }
            draft.audioMatch.swapAt(index, index + offset)
        } else if let index = draft.composite.firstIndex(where: { $0.id == id }) {
            guard draft.composite.indices.contains(index + offset) else { return }
            draft.composite.swapAt(index, index + offset)
        } else {
            return
        }
        syncLinearGraphIfPresent()
        unsaved = true
    }

    func remove(_ id: UUID) {
        guard canEdit else { return }
        if draft.hasBranchingGraph,
           let node = draft.graph?.nodes.first(where: {
               if case .step(let step) = $0.kind { return step.id == id }
               return false
           }) {
            deleteGraphNode(node.id, healConnections: true)
            return
        }
        if let index = draft.steps.firstIndex(where: { $0.id == id }) {
            draft.steps.remove(at: index)
        } else if let index = draft.unify.firstIndex(where: { $0.id == id }) {
            draft.unify.remove(at: index)
        } else if let index = draft.audioMatch.firstIndex(where: { $0.id == id }) {
            draft.audioMatch.remove(at: index)
        } else if let index = draft.composite.firstIndex(where: { $0.id == id }) {
            draft.composite.remove(at: index)
        } else {
            return
        }
        syncLinearGraphIfPresent()
        unsaved = true
    }

    func revert() {
        guard canEdit else { return }
        draft = saved.first { $0.id == draft.id } ?? AutomationWorkflow(name: "Untitled Workflow")
        unsaved = false
        report = []
        message = nil
        resetGraphSessionState(clearDryRun: true)
    }

    /// Saves the draft to the library. `onSaved` runs once the library is written.
    func save(onSaved: (() -> Void)? = nil) {
        guard canEdit else { return }
        var entry = draft
        entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = saved
        if let index = next.firstIndex(where: { $0.id == entry.id }) { next[index] = entry }
        else { next.append(entry) }
        write(next, validating: entry) { [self] in
            draft = entry
            unsaved = false
            graphError = nil
            inspectedNodePreview = nil
            if let selectedNodeID, entry.effectiveGraph.node(id: selectedNodeID) == nil {
                self.selectedNodeID = nil
            }
            showStatus("Saved “\(entry.name)”.")
            onSaved?()
        }
    }

    func removeSaved(_ id: UUID) {
        guard canEdit else { return }
        write(saved.filter { $0.id != id }) { [self] in
            if batchWorkflowID == id { batchWorkflowID = nil }
            if draft.id == id {
                unsaved = false
                select(nil)
            }
        }
    }

    func importWorkflow(from url: URL) {
        guard canEdit, !unsaved else { return }
        do {
            let imported = try AutomationWorkflow.load(from: url)
            draft = AutomationWorkflow(name: imported.name, steps: imported.steps, unify: imported.unify,
                                       audioMatch: imported.audioMatch, composite: imported.composite,
                                       graph: imported.graph)
            resetGraphSessionState(clearDryRun: true)
            unsaved = true
            save()
        } catch { showStatus(error.localizedDescription) }
    }

    func exportWorkflow(to url: URL) {
        guard canEdit else { return }
        let workflow = draft
        saving = true
        Task {
            defer { saving = false }
            do {
                try await Task.detached(priority: .utility) {
                    try Self.workflowData(workflow).write(to: url, options: .atomic)
                }.value
                showStatus("Exported “\(workflow.name)”.")
            } catch { showStatus(error.localizedDescription) }
        }
    }

    private nonisolated static func workflowData(_ workflow: AutomationWorkflow) throws -> Data {
        try workflow.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(workflow)
        guard data.count <= AutomationWorkflow.fileSizeLimit else {
            throw LuttyError.message("This workflow exceeds the portable file size limit. Remove steps and try again.")
        }
        return data
    }

    private func write(_ workflows: [AutomationWorkflow], validating entry: AutomationWorkflow? = nil,
                       completion: @escaping () -> Void) {
        guard loaded, canWriteLibrary else {
            showStatus("The workflow library could not be updated.")
            return
        }
        saving = true
        let url = library
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    if let entry { _ = try Self.workflowData(entry) }
                    let data = try JSONEncoder().encode(workflows)
                    guard data.count <= 32 * 1024 * 1024 else {
                        throw LuttyError.message("The workflow library is too large.")
                    }
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                }.value
                saved = workflows
                saving = false
                completion()
            } catch {
                showStatus(error.localizedDescription)
                saving = false
            }
        }
    }

    func startRun() {
        running = true
        message = nil
        report = []
    }

    func endRun(_ items: [AutomationRunItem], message: String) {
        running = false
        report = items
        self.message = message
        LuttySectionRegistry.open("workflows.lastRun")
    }

    /// Show the outcome of applying or previewing Unify steps, which run at once rather than as a background job.
    func note(_ message: String) {
        report = []
        showStatus(message)
    }

    private func showStatus(_ text: String) {
        message = text
        LuttySectionRegistry.open("workflows.lastRun")
    }

    // MARK: - Graph Mutations, Undo & Dry-Run State

    private func resetGraphSessionState(clearDryRun: Bool) {
        graphUndo.clear()
        graphError = nil
        inspectedNodePreview = nil
        selectedNodeID = nil
        if clearDryRun {
            dryRunReport = nil
            dryRunWorkflowID = nil
            dryRunTargetCount = 0
            dryRunRunning = false
        }
    }

    private func invalidateDraftDryRunIfNeeded() {
        if dryRunWorkflowID == draft.id {
            dryRunReport = nil
            dryRunWorkflowID = nil
            dryRunTargetCount = 0
            dryRunRunning = false
        }
        inspectedNodePreview = nil
    }

    private func syncLinearGraphIfPresent() {
        guard draft.graph != nil, !draft.hasBranchingGraph else { return }
        let rebuilt = WorkflowGraph.fromLinear(
            steps: draft.steps,
            unify: draft.unify,
            audioMatch: draft.audioMatch,
            composite: draft.composite
        )
        draft.setGraph(rebuilt)
        invalidateDraftDryRunIfNeeded()
    }

    private func appendRecordedStepToBranchingGraph(_ step: AutomationStep) {
        let before = draft.effectiveGraph
        var next = before
        let source = preferredAutoConnectSource(in: next)
        let position = suggestedPosition(in: next, connectingFrom: source)
        let node = WorkflowNode(kind: .step(step), position: position)
        do {
            try next.addNode(node)
            if let source {
                try next.connect(from: source.nodeID, port: source.port, to: node.id, replaceExistingFromPort: false)
            }
            try next.validate()
            graphUndo.record(before: before, label: "Record \(step.title)")
            draft.setGraph(next)
            selectedNodeID = node.id
            unsaved = true
            graphError = nil
            invalidateDraftDryRunIfNeeded()
        } catch {
            graphError = error.localizedDescription
        }
    }

    @discardableResult
    func applyGraphMutation(
        label: String,
        coalesceKey: String? = nil,
        _ mutate: (inout WorkflowGraph) throws -> Void
    ) -> Bool {
        guard canEdit, !running else { return false }
        let before = draft.effectiveGraph
        var next = before
        do {
            try mutate(&next)
            try next.validate()
        } catch {
            graphError = error.localizedDescription
            return false
        }
        graphUndo.record(before: before, label: label, coalesceKey: coalesceKey)
        draft.setGraph(next)
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        return true
    }

    func undoGraph() {
        guard canEdit, !running else { return }
        guard let restored = graphUndo.undo(current: draft.effectiveGraph) else { return }
        draft.setGraph(restored)
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        if let selectedNodeID, restored.node(id: selectedNodeID) == nil {
            self.selectedNodeID = nil
        }
    }

    func redoGraph() {
        guard canEdit, !running else { return }
        guard let restored = graphUndo.redo(current: draft.effectiveGraph) else { return }
        draft.setGraph(restored)
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        if let selectedNodeID, restored.node(id: selectedNodeID) == nil {
            self.selectedNodeID = nil
        }
    }

    @discardableResult
    func addGraphNode(
        _ kind: WorkflowNode.Kind,
        title: String? = nil,
        at position: WorkflowPoint? = nil,
        connectingFrom source: (UUID, WorkflowPort)? = nil
    ) -> UUID? {
        guard canEdit, !running else { return nil }
        let current = draft.effectiveGraph
        let autoSource: (nodeID: UUID, port: WorkflowPort)?
        let replaceExisting: Bool
        if let source {
            autoSource = (source.0, source.1)
            replaceExisting = true
        } else {
            autoSource = preferredAutoConnectSource(in: current)
            replaceExisting = false
        }
        let resolvedPosition = position ?? suggestedPosition(in: current, connectingFrom: autoSource)
        let node = WorkflowNode(kind: kind, title: title, enabled: true, position: resolvedPosition)
        let ok = applyGraphMutation(label: "Add \(node.displayTitle)") { graph in
            try graph.addNode(node)
            if let autoSource {
                try graph.connect(
                    from: autoSource.nodeID,
                    port: autoSource.port,
                    to: node.id,
                    replaceExistingFromPort: replaceExisting
                )
            }
        }
        guard ok else { return nil }
        selectedNodeID = node.id
        return node.id
    }

    func previewMoveGraphNode(_ id: UUID, to position: WorkflowPoint) {
        guard canEdit, !running, position.isFinite else { return }
        var next = draft.effectiveGraph
        guard let index = next.nodes.firstIndex(where: { $0.id == id }) else { return }
        next.nodes[index].position = position
        draft.setGraph(next)
    }

    func commitMoveGraphNode(_ id: UUID, beforeGraph: WorkflowGraph, to position: WorkflowPoint) {
        guard canEdit, !running, position.isFinite else { return }
        let original = beforeGraph.node(id: id)?.position
        if let original, abs(original.x - position.x) < 0.5, abs(original.y - position.y) < 0.5 {
            draft.setGraph(beforeGraph)
            return
        }
        var next = beforeGraph
        do {
            try next.moveNode(id, to: position)
            try next.validate()
        } catch {
            draft.setGraph(beforeGraph)
            graphError = error.localizedDescription
            return
        }
        graphUndo.record(before: beforeGraph, label: "Move Node")
        draft.setGraph(next)
        unsaved = true
        graphError = nil
    }

    func connectGraphPort(from: UUID, port: WorkflowPort, to: UUID) {
        applyGraphMutation(label: "Connect Nodes") { graph in
            try graph.connect(from: from, port: port, to: to, replaceExistingFromPort: true)
        }
    }

    func disconnectGraphEdge(_ edgeID: UUID) {
        applyGraphMutation(label: "Disconnect Wire") { graph in
            graph.disconnect(edgeID: edgeID)
        }
    }

    @discardableResult
    func insertNewGraphNodeOntoEdge(
        _ kind: WorkflowNode.Kind,
        title: String? = nil,
        ontoEdge edgeID: UUID,
        at position: WorkflowPoint? = nil
    ) -> UUID? {
        guard canEdit, !running else { return nil }
        let current = draft.effectiveGraph
        let midpoint: WorkflowPoint
        if let position, position.isFinite {
            midpoint = position
        } else if let edge = current.edges.first(where: { $0.id == edgeID }),
                  let source = current.node(id: edge.fromNode),
                  let target = current.node(id: edge.toNode) {
            let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
            let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
            let mid = WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3)
            midpoint = WorkflowPoint(
                x: mid.x - WorkflowCanvasGeometry.nodeWidth / 2.0,
                y: mid.y - WorkflowCanvasGeometry.nodeBaseHeight / 2.0
            )
        } else {
            midpoint = suggestedPosition(in: current, connectingFrom: nil)
        }
        let node = WorkflowNode(kind: kind, title: title, enabled: true, position: midpoint)
        let ok = applyGraphMutation(label: "Insert \(node.displayTitle)") { graph in
            try graph.insertNode(node, ontoEdge: edgeID)
        }
        guard ok else { return nil }
        selectedNodeID = node.id
        return node.id
    }

    func spliceExistingGraphNodeOntoEdge(
        _ nodeID: UUID,
        ontoEdge edgeID: UUID,
        position: WorkflowPoint? = nil,
        beforeGraph: WorkflowGraph? = nil
    ) {
        guard canEdit, !running else { return }
        let base = beforeGraph ?? draft.effectiveGraph
        var next = base
        do {
            try next.spliceExistingNode(nodeID, ontoEdge: edgeID)
            if let position, position.isFinite {
                try next.moveNode(nodeID, to: position)
            } else if let edge = base.edges.first(where: { $0.id == edgeID }),
                      let source = base.node(id: edge.fromNode),
                      let target = base.node(id: edge.toNode),
                      let node = next.node(id: nodeID) {
                let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
                let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
                let mid = WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3)
                try next.moveNode(
                    nodeID,
                    to: WorkflowPoint(
                        x: mid.x - WorkflowCanvasGeometry.nodeWidth / 2.0,
                        y: mid.y - WorkflowCanvasGeometry.nodeHeight(for: node) / 2.0
                    )
                )
            }
            try next.validate()
        } catch {
            if beforeGraph != nil { draft.setGraph(base) }
            graphError = error.localizedDescription
            return
        }
        graphUndo.record(before: base, label: "Insert Node on Wire")
        draft.setGraph(next)
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
    }

    func toggleGraphNodeEnabled(_ id: UUID) {
        guard let node = draft.effectiveGraph.node(id: id), !node.isInput else { return }
        let nextEnabled = !node.enabled
        applyGraphMutation(label: nextEnabled ? "Enable Node" : "Bypass Node") { graph in
            try graph.setEnabled(nextEnabled, forNode: id)
        }
    }

    func duplicateGraphNode(_ id: UUID) {
        var duplicatedID: UUID?
        let ok = applyGraphMutation(label: "Duplicate Node") { graph in
            let dup = try graph.duplicateNode(id)
            duplicatedID = dup.id
        }
        if ok, let duplicatedID {
            selectedNodeID = duplicatedID
        }
    }

    func deleteGraphNode(_ id: UUID, healConnections: Bool = true) {
        let ok = applyGraphMutation(label: "Delete Node") { graph in
            try graph.deleteNode(id, healConnections: healConnections)
        }
        if ok, selectedNodeID == id {
            selectedNodeID = nil
        }
    }

    func updateGraphNodeTitle(_ id: UUID, title: String?) {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == true) ? nil : title
        guard let existing = draft.effectiveGraph.node(id: id), existing.title != normalized else { return }
        applyGraphMutation(label: "Rename Node", coalesceKey: "title:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id) else {
                throw LuttyError.message("The node to update does not exist.")
            }
            node.title = normalized
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeCondition(_ id: UUID, condition: WorkflowCondition) {
        applyGraphMutation(label: "Edit Condition", coalesceKey: "condition:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id) else {
                throw LuttyError.message("The node to update does not exist.")
            }
            switch node.kind {
            case .ifElse:
                node.kind = .ifElse(condition)
            case .filter:
                node.kind = .filter(condition)
            default:
                return
            }
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeSwitchCases(_ id: UUID, cases: [WorkflowRouteCase]) {
        applyGraphMutation(label: "Edit Switch Cases", coalesceKey: "switch:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id), case .switchRoute = node.kind else {
                throw LuttyError.message("The switch node to update does not exist.")
            }
            graph.edges.removeAll { edge in
                guard edge.fromNode == id else { return false }
                if case .route(let idx) = edge.fromPort {
                    return idx >= cases.count
                }
                return false
            }
            node.kind = .switchRoute(cases)
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeExportTarget(_ id: UUID, target: WorkflowExportTarget) {
        applyGraphMutation(label: "Edit Export Target", coalesceKey: "export:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id), case .exportPreset = node.kind else {
                throw LuttyError.message("The export node to update does not exist.")
            }
            node.kind = .exportPreset(target)
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeStepTitle(_ id: UUID, title: String) {
        applyGraphMutation(label: "Rename Step", coalesceKey: "stepTitle:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id), case .step(var step) = node.kind else {
                throw LuttyError.message("The step node to update does not exist.")
            }
            step.title = title
            node.kind = .step(step)
            try graph.updateNode(node)
        }
    }

    func tidyGraphLayout() {
        applyGraphMutation(label: "Tidy Layout") { graph in
            graph.tidyLayout()
        }
    }

    func createFromTemplate(_ template: AutomationWorkflow) {
        guard canEdit, !unsaved, !running else { return }
        draft = AutomationWorkflow(
            id: UUID(),
            name: template.name,
            steps: template.steps,
            unify: template.unify,
            audioMatch: template.audioMatch,
            composite: template.composite,
            graph: template.graph
        )
        report = []
        message = nil
        resetGraphSessionState(clearDryRun: true)
        unsaved = true
        viewMode = .graph
        let graph = draft.effectiveGraph
        selectedNodeID = graph.nodes.first(where: { node in
            switch node.kind {
            case .ifElse, .switchRoute, .filter: true
            default: false
            }
        })?.id ?? graph.nodes.first(where: { !$0.isInput })?.id
        LuttySectionRegistry.open("workflows.workflow")
    }

    func clearGraphError() {
        graphError = nil
    }

    func beginDryRun(workflowID: UUID, targetCount: Int) {
        dryRunWorkflowID = workflowID
        dryRunTargetCount = targetCount
        dryRunRunning = true
        dryRunReport = nil
    }

    func updateDryRunProgress(workflowID: UUID, report: WorkflowDryRunReport) {
        guard dryRunWorkflowID == workflowID else { return }
        dryRunReport = report
    }

    func finishDryRun(workflowID: UUID, report: WorkflowDryRunReport?) {
        if let report {
            guard dryRunWorkflowID == workflowID else { return }
            dryRunReport = report
            dryRunRunning = false
        } else {
            dryRunReport = nil
            dryRunWorkflowID = nil
            dryRunTargetCount = 0
            dryRunRunning = false
        }
    }

    private func freeOutgoingPort(for node: WorkflowNode, in graph: WorkflowGraph) -> WorkflowPort? {
        let used = Set(graph.edges.filter { $0.fromNode == node.id }.map(\.fromPort))
        return node.allowedOutgoingPorts.first { !used.contains($0) }
    }

    private func preferredAutoConnectSource(in graph: WorkflowGraph) -> (nodeID: UUID, port: WorkflowPort)? {
        if let selectedNodeID,
           let selected = graph.node(id: selectedNodeID),
           let port = freeOutgoingPort(for: selected, in: graph) {
            return (selected.id, port)
        }
        let ordered = (try? graph.topologicalOrder()) ?? graph.nodes
        for node in ordered.reversed() where !node.isInput {
            if case .exportPreset = node.kind { continue }
            if let port = freeOutgoingPort(for: node, in: graph) {
                return (node.id, port)
            }
        }
        if let input = graph.inputNode, let port = freeOutgoingPort(for: input, in: graph) {
            return (input.id, port)
        }
        return nil
    }

    private func suggestedPosition(
        in graph: WorkflowGraph,
        connectingFrom source: (nodeID: UUID, port: WorkflowPort)?
    ) -> WorkflowPoint {
        var candidate: WorkflowPoint
        if let source, let sourceNode = graph.node(id: source.nodeID) {
            let yOffset: Double = switch source.port {
            case .trueBranch: -70
            case .falseBranch: 70
            case .elseBranch: 120
            case .route(let index): Double(index) * 90 - 45
            case .out, .in: 0
            }
            candidate = WorkflowPoint(x: sourceNode.position.x + 260, y: sourceNode.position.y + yOffset)
        } else {
            let maxX = graph.nodes.map(\.position.x).max() ?? 0
            candidate = WorkflowPoint(x: maxX + 260, y: 0)
        }
        while graph.nodes.contains(where: { abs($0.position.x - candidate.x) < 48 && abs($0.position.y - candidate.y) < 48 }) {
            candidate.y += 120
        }
        return candidate
    }
}

struct AutomationRunItem: Identifiable, Sendable {
    let id: URL
    let error: String?
    var filteredOut: Bool = false
    var routeSummary: String? = nil
    var scheduledExports: [String] = []
}

/// What the app-wide record command does now. The menu bar uses it, so recording can start or pause on any tab.
enum WorkflowRecordingCommand: Equatable, Sendable {
    /// A recording is in progress; the command pauses it.
    case pause
    /// Record edits on the current file.
    case recordCurrentFile
    /// Unify is open: record changes to the Unify reel.
    case recordUnify
    /// Record › Composite is open: record changes to the Composite project.
    case recordComposite

    var menuTitle: String {
        switch self {
        case .pause: "Pause Workflow Recording"
        case .recordCurrentFile: "Record Workflow"
        case .recordUnify: "Record Unify Changes"
        case .recordComposite: "Record Composite Changes"
        }
    }

    /// The command for a recording state and the current page.
    static func current(recording: Bool, onUnify: Bool, onComposite: Bool = false) -> Self {
        if recording { return .pause }
        if onUnify { return .recordUnify }
        if onComposite { return .recordComposite }
        return .recordCurrentFile
    }
}

extension Workspace {
    var workflowRecordingCommand: WorkflowRecordingCommand {
        .current(
            recording: automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite,
            onUnify: page == .unify,
            onComposite: isCompositeActive
        )
    }

    /// Why the record command cannot run now, or nil when it can.
    var workflowRecordingUnavailableReason: String? {
        let command = workflowRecordingCommand
        guard command != .pause else { return nil }
        if !automation.loaded { return "Workflows are still loading." }
        if automation.running { return "Wait for the running workflow to finish." }
        if !automation.canEdit { return "Wait for the workflow to finish saving or processing steps." }
        if command == .recordCurrentFile, selection == nil { return "Show a photo or video in the preview to record edits on it." }
        return nil
    }

    /// Starts recording on the current file, on the Unify reel, or on Composite, or pauses the recording.
    /// New steps go at the end of the workflow open in Workflows.
    func performWorkflowRecordingCommand() {
        guard workflowRecordingUnavailableReason == nil else { return }
        switch workflowRecordingCommand {
        case .pause: pauseWorkflowRecording()
        case .recordUnify: automation.beginUnify()
        case .recordComposite: automation.beginComposite()
        case .recordCurrentFile: if let selection { beginWorkflowRecording(on: selection) }
        }
    }

    /// Starts recording edits to `asset`, inserting new steps at `index` (at the end by default). The Workflows page
    /// and the Lutty Tools command both start here, so recording on the tutorial's sample is its Record step.
    func beginWorkflowRecording(on asset: URL, at index: Int? = nil) {
        // The tutorial's next edit is a style click, which changes nothing, and so records no step, when the sample
        // already has that style alone (after Edit a Video, or an earlier run). Clear the style before recording.
        if tutorials.expected == .record, asset == tutorials.run?.source, asset == selection, automation.canEdit,
           !automation.running, grade.look != nil || !grade.styleLayers.isEmpty {
            activateStyleTile(nil)
        }
        automation.begin(on: asset, at: index)
        if automation.recordingAsset == asset, asset == tutorials.run?.source { tutorials.perform(.record) }
    }

    /// Pauses the recording in progress. The Workflows page and the Lutty Tools command pause here; the recording
    /// badge, which has only the automation workspace, reports its pause to the tutorial itself.
    func pauseWorkflowRecording() {
        let recording = automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite
        automation.pause()
        if recording { tutorials.perform(.pause) }
    }

    /// Saves the open workflow. The tutorial's Save step advances once the library is written.
    func saveWorkflow() {
        automation.save(onSaved: { [weak self] in self?.tutorials.perform(.saveWorkflow) })
    }
}
